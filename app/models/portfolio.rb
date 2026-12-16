class Portfolio < ApplicationRecord
  DEMO_SEED_KEY = "investment-demo".freeze
  TARGET_PERCENTAGE_SCALE = 10

  class InvalidAllocationError < StandardError; end
  class InvalidPriceError < StandardError; end
  class InvalidHoldingsError < StandardError; end

  has_many :positions, dependent: :destroy
  has_many :stocks, through: :positions

  has_many :allocations, dependent: :destroy
  has_many :allocated_stocks, through: :allocations, source: :stock

  validates :name, presence: true
  validates :seed_key, uniqueness: true, allow_nil: true

  scope :demo, -> { where(seed_key: DEMO_SEED_KEY) }

  def demo?
    seed_key == DEMO_SEED_KEY
  end

  def total_value
    position_market_values.values.sum(BigDecimal("0"))
  end

  # Weights describe invested value, not the number of shares. A zero-value
  # portfolio has undefined weights, represented by nil rather than 0%.
  # Otherwise returns { Stock => BigDecimal }, including zero-quantity positions.
  def current_weights
    values = position_market_values
    total = values.values.sum(BigDecimal("0"))
    return nil if total.zero?

    values.transform_values { |value| value / total }
  end

  def total_allocation_weight
    allocations.sum(:target_weight)
  end

  # Incomplete distributions can be saved while being edited. This query does
  # not impose a cross-record validation on individual allocations.
  def fully_allocated?
    total_allocation_weight == BigDecimal("1")
  end

  # A read-only snapshot for the dashboard. All instruments use the same batch
  # of quotes, including targets that do not yet have a position.
  def financial_snapshot
    ApplicationRecord.uncached do
      build_financial_snapshot(load_financial_state)
    end
  end

  def trade_totals(operations)
    [ "BUY", "SELL" ].index_with do |action|
      operations.select { |operation| operation.fetch(:action) == action }
        .sum(BigDecimal("0")) { |operation| operation.fetch(:amount) }
    end
  end

  # Editing is separate from rebalance. Validate the entire submitted set before
  # saving anything; a transaction also rolls back any later persistence error.
  # The portfolio lock serializes dashboard edits, and stock locks are acquired
  # in ID order because quotes can be shared by several portfolios.
  def update_holdings(rows)
    errors.clear
    with_lock do
      holdings = positions.reload.index_by(&:stock_id)
      targets = allocations.reload.index_by(&:stock_id)
      ids = holdings.keys | targets.keys
      changes = normalize_holding_changes(rows, ids)
      stocks = Stock.where(id: ids).order(:id).lock.index_by(&:id)
      records = []

      changes.each do |id, change|
        stock = stocks.fetch(id)
        stock.last_price = change[:last_price]
        position = holdings[id] || positions.build(stock: stock)
        position.quantity = change[:quantity]
        allocation = targets[id] || allocations.build(stock: stock)
        allocation.target_weight = percentage_weight(change[:target_percentage], stock.symbol)
        records.concat([ stock, position, allocation ])
        targets[id] = allocation
      end

      invalid = records.reject(&:valid?)
      if invalid.any?
        messages = invalid.flat_map do |record|
          symbol = record.is_a?(Stock) ? record.symbol : stocks.fetch(record.stock_id).symbol
          record.errors.full_messages.map { |message| "#{symbol}: #{message}" }
        end
        raise InvalidHoldingsError, messages.join(". ")
      end
      validate_target_distribution!(targets)

      records.each do |record|
        # Zero inputs need not create a new holding or target relationship.
        next if record.new_record? && record.is_a?(Position) && record.quantity.zero?
        next if record.new_record? && record.is_a?(Allocation) && record.target_weight.zero?

        record.save!
      end
    end
    true
  rescue InvalidHoldingsError, InvalidAllocationError, ActiveRecord::RecordInvalid => error
    errors.add(:base, error.message)
    false
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::InvalidForeignKey
    errors.add(:base, "The portfolio changed while saving. Reload the page and try again.")
    false
  end

  # A proposal only: amounts use a single fresh batch of quotes and quantities
  # remain fractional. Nothing is saved and no database transaction is opened.
  # An optional block receives the valuation used for this proposal, so the UI
  # can present it without fetching a second, potentially different set of prices.
  def rebalance
    ApplicationRecord.uncached do
      state = load_financial_state(validate_targets: true)
      operations = state.fetch(:stock_ids).filter_map do |stock_id|
        # Unallocated holdings target zero; unheld targets start at zero value.
        weight = state.fetch(:targets)[stock_id]&.target_weight || BigDecimal("0")
        difference = state.fetch(:total_value) * weight - state.fetch(:values).fetch(stock_id, BigDecimal("0"))
        next if difference.zero?

        quote = state.fetch(:quotes).fetch(stock_id)
        {
          stock_id: stock_id,
          symbol: quote.fetch(:symbol),
          action: difference.positive? ? "BUY" : "SELL",
          quantity: difference.abs / quote.fetch(:price),
          amount: difference.abs
        }
      end
      yield build_financial_snapshot(state) if block_given?
      operations
    end
  end

  private
    def load_financial_state(validate_targets: false)
      # Projections force fresh reads even when associations were already loaded.
      holdings = positions.select(:stock_id, :quantity).index_by(&:stock_id)
      targets = allocations.select(:stock_id, :target_weight).index_by(&:stock_id)
      # An invalid distribution remains invalid even when there is no capital.
      validate_target_distribution!(targets) if validate_targets
      stock_ids = holdings.keys | targets.keys
      quotes = rebalance_quotes(stock_ids)
      values = holdings.transform_values do |position|
        position.quantity * quotes.fetch(position.stock_id).fetch(:price)
      end
      { holdings: holdings, targets: targets, stock_ids: stock_ids, quotes: quotes,
        values: values, total_value: values.values.sum(BigDecimal("0")) }
    end

    def build_financial_snapshot(state)
      total = state.fetch(:total_value)
      rows = state.fetch(:stock_ids).map do |id|
        quote = state.fetch(:quotes).fetch(id)
        value = state.fetch(:values).fetch(id, BigDecimal("0"))
        { stock_id: id, symbol: quote.fetch(:symbol),
          quantity: state.fetch(:holdings)[id]&.quantity || BigDecimal("0"),
          last_price: quote.fetch(:price), market_value: value,
          # Zero capital has undefined weights, rather than a misleading 0% each.
          current_weight: total.zero? ? nil : value / total,
          target_weight: state.fetch(:targets)[id]&.target_weight || BigDecimal("0") }
      end
      { rows: rows, total_value: total,
        target_total: rows.sum(BigDecimal("0")) { |row| row.fetch(:target_weight) } }
    end

    def normalize_holding_changes(rows, expected_ids)
      changes = Array(rows).map do |row|
        change = row.symbolize_keys
        [ Integer(change[:stock_id].to_s, 10), change ]
      end
      ids = changes.map(&:first)
      unless ids.uniq.size == ids.size && ids.sort == expected_ids.sort && ids.any?
        raise InvalidHoldingsError, "Submit each portfolio instrument exactly once. Reload the page and try again."
      end

      changes.to_h
    rescue ArgumentError, TypeError
      raise InvalidHoldingsError, "Invalid instrument identifier. Reload the page and try again."
    end

    def percentage_weight(value, symbol)
      percentage = BigDecimal(value.to_s)
      unless percentage.finite? && percentage.between?(0, 100)
        raise ArgumentError
      end
      # A weight has 12 decimal places; its percentage can have at most 10.
      # Reject excess precision before ActiveRecord can round the submitted set.
      unless percentage == percentage.round(TARGET_PERCENTAGE_SCALE)
        raise InvalidHoldingsError,
          "#{symbol}: target percentage supports at most #{TARGET_PERCENTAGE_SCALE} decimal places."
      end

      percentage / BigDecimal("100")
    rescue ArgumentError
      raise InvalidHoldingsError, "#{symbol}: target percentage must be a number between 0 and 100."
    end

    def validate_target_distribution!(targets)
      total = targets.values.sum(BigDecimal("0"), &:target_weight)
      unless total == BigDecimal("1")
        raise InvalidAllocationError, "Target allocation weights must sum to 1 (received #{total.to_s("F")})"
      end
    end

    def rebalance_quotes(stock_ids)
      # All prices come from the same SELECT, including instruments not yet held.
      # Copy each quote once; no further Stock reads occur during this execution.
      stocks = Stock.where(id: stock_ids).index_by(&:id)
      stock_ids.to_h do |stock_id|
        stock = stocks[stock_id]
        price = stock&.current_price
        unless price&.finite? && price.positive?
          raise InvalidPriceError, "Stock #{stock_id} requires an available positive price"
        end

        [ stock_id, { symbol: stock.symbol, price: price } ]
      end
    end

    def position_market_values
      # Load prices in one additional query, regardless of position count.
      # No memoization: each call reads the currently persisted holdings/quotes.
      positions.includes(:stock).to_h do |position|
        [ position.stock, position.market_value ]
      end
    end
end
