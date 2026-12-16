require "test_helper"

class PortfolioRebalanceInvariantsTest < ActiveSupport::TestCase
  # Absolute tolerances for these deterministic, small-value scenarios. They
  # account for repeating decimal divisions, not fees or discarded adjustments.
  MONEY_TOLERANCE = BigDecimal("1e-24")
  WEIGHT_TOLERANCE = BigDecimal("1e-24")

  setup do
    @portfolio = Portfolio.create!(name: "Five instruments")
    @stocks = {}
    @prices = {}
    @quantities = {}
    @target_weights = {}

    # Total = 30 + 35 + 27.5 + 6.5 = 99.
    # Target values = 19.8, 24.75, 34.65, 0, 19.8.
    [
      [ "ALPHA", "3", "10", "0.2" ],
      [ "BETA", "7", "5", "0.25" ],
      [ "GAMMA", "11", "2.5", "0.35" ],
      [ "EXIT", "13", "0.5", nil ],
      [ "NEW", "17", nil, "0.2" ]
    ].each do |symbol, price, quantity, weight|
      stock = Stock.create!(symbol: symbol, last_price: price)
      @stocks[symbol] = stock
      @prices[stock.id] = BigDecimal(price)
      @quantities[stock.id] = quantity ? BigDecimal(quantity) : BigDecimal("0")
      @target_weights[stock.id] = weight ? BigDecimal(weight) : BigDecimal("0")
      @portfolio.positions.create!(stock: stock, quantity: quantity) if quantity
      @portfolio.allocations.create!(stock: stock, target_weight: weight) if weight
    end
  end

  test "sales finance purchases including repeating fractional quantities" do
    operations = @portfolio.rebalance
    purchases = operations.select { |entry| entry.fetch(:action) == "BUY" }
    sales = operations.select { |entry| entry.fetch(:action) == "SELL" }
    purchase_amount = purchases.sum(BigDecimal("0")) { |entry| entry.fetch(:amount) }
    sale_amount = sales.sum(BigDecimal("0")) { |entry| entry.fetch(:amount) }

    assert_equal 5, operations.size
    assert_equal 5, operations.map { |entry| entry.fetch(:stock_id) }.uniq.size
    assert_decimal_close BigDecimal("26.95"), purchase_amount, MONEY_TOLERANCE
    assert_decimal_close BigDecimal("26.95"), sale_amount, MONEY_TOLERANCE
    assert_decimal_close sale_amount, purchase_amount, MONEY_TOLERANCE

    operations.each do |entry|
      assert_includes [ "BUY", "SELL" ], entry.fetch(:action)
      assert_operator entry.fetch(:quantity), :>, 0
      assert_operator entry.fetch(:amount), :>, 0
      assert_decimal_close entry.fetch(:amount),
        entry.fetch(:quantity) * @prices.fetch(entry.fetch(:stock_id)), MONEY_TOLERANCE
    end
  end

  test "simulating suggested quantities achieves all five target weights and preserves capital" do
    assert_simulated_distribution @portfolio.rebalance, @prices, BigDecimal("99")
  end

  test "successful proposals leave every persisted position attribute unchanged" do
    before = persisted_positions

    2.times do
      assert_equal 5, @portfolio.rebalance.size
      assert_equal before, persisted_positions
    end
  end

  test "rejected proposals also leave persisted positions unchanged" do
    @portfolio.allocations.find_by!(stock: @stocks.fetch("ALPHA")).update!(target_weight: "0.1")
    before = persisted_positions

    assert_raises(Portfolio::InvalidAllocationError) { @portfolio.rebalance }
    assert_equal before, persisted_positions
  end

  test "identical inputs produce equivalent proposals across repeated calls and instances" do
    first = @portfolio.rebalance
    # Warm associations as a caller might before requesting another proposal.
    @portfolio.positions.includes(:stock).load
    @portfolio.allocations.includes(:stock).load

    [ @portfolio.rebalance, Portfolio.find(@portfolio.id).rebalance ].each do |result|
      assert_equal 5, result.size
      assert_equal first.index_by { |entry| entry.fetch(:stock_id) },
        result.index_by { |entry| entry.fetch(:stock_id) }
    end
  end

  test "updating one quote changes subsequent valuations and proposals consistently" do
    previous = @portfolio.rebalance.index_by { |entry| entry.fetch(:stock_id) }
    alpha = @stocks.fetch("ALPHA")
    alpha.update!(last_price: "6")
    prices = @prices.merge(alpha.id => BigDecimal("6"))
    operations = @portfolio.rebalance
    updated = operations.index_by { |entry| entry.fetch(:stock_id) }

    # Capital is now 129. ALPHA is worth 60, with a target of 25.8:
    # sell 34.2 / 6 = 5.7 shares. BETA must now sell 35 - 32.25 = 2.75.
    assert_equal BigDecimal("129"), @portfolio.total_value
    assert_decimal_close BigDecimal("60") / BigDecimal("129"),
      @portfolio.current_weights.fetch(alpha), WEIGHT_TOLERANCE
    assert_not_equal previous, updated
    assert_equal "SELL", updated.fetch(alpha.id).fetch(:action)
    assert_equal BigDecimal("34.2"), updated.fetch(alpha.id).fetch(:amount)
    assert_equal BigDecimal("5.7"), updated.fetch(alpha.id).fetch(:quantity)
    assert_equal BigDecimal("2.75"), updated.fetch(@stocks.fetch("BETA").id).fetch(:amount)
    assert_simulated_distribution operations, prices, BigDecimal("129")
  end

  test "query count stays bounded when instruments grow from four to forty" do
    counts = [ [ 4, "0.25" ], [ 40, "0.025" ] ].map do |size, weight|
      portfolio = Portfolio.create!(name: "#{size} instruments")
      size.times do |index|
        stock = Stock.create!(symbol: "SIZE#{size}_#{index}", last_price: (index + 3).to_s)
        # Include target-only instruments to exercise both sides of the union.
        portfolio.positions.create!(stock: stock, quantity: "3.25") if index.even?
        portfolio.allocations.create!(stock: stock, target_weight: weight)
      end

      queries = []
      subscriber = ->(event) do
        payload = event.payload
        if payload[:name] != "SCHEMA" && payload[:sql].match?(/\ASELECT\b/i)
          queries << payload[:sql]
        end
      end

      ApplicationRecord.uncached do
        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
          assert_not_empty portfolio.rebalance
        end
      end

      assert_operator queries.size, :>, 0
      assert_operator queries.size, :<=, 3, "#{size} instruments: #{queries.join("\n")}"
      queries.size
    end

    assert_equal counts.first, counts.last, "Queries must not grow with instrument count"
  end

  private
    def assert_decimal_close(expected, actual, tolerance)
      assert_operator (actual - expected).abs, :<=, tolerance,
        "Expected #{expected.to_s("F")}, got #{actual.to_s("F")} (tolerance #{tolerance.to_s("F")})"
    end

    def assert_simulated_distribution(operations, prices, expected_total)
      # Simulate exclusively in memory using quantities, not reported amounts:
      # this independently checks the observable effect of the proposal.
      quantities = @quantities.dup
      operations.each do |entry|
        direction = case entry.fetch(:action)
        when "BUY" then 1
        when "SELL" then -1
        else flunk "Unknown action: #{entry.fetch(:action)}"
        end
        quantities[entry.fetch(:stock_id)] += direction * entry.fetch(:quantity)
      end

      values = quantities.to_h do |stock_id, quantity|
        assert_operator quantity, :>=, 0, "No simulated short position for #{stock_id}"
        [ stock_id, quantity * prices.fetch(stock_id) ]
      end
      total = values.values.sum(BigDecimal("0"))
      assert_decimal_close expected_total, total, MONEY_TOLERANCE

      @target_weights.each do |stock_id, weight|
        assert_decimal_close weight, values.fetch(stock_id) / total, WEIGHT_TOLERANCE
      end
    end

    def persisted_positions
      @portfolio.positions.order(:id).map(&:attributes)
    end
end
