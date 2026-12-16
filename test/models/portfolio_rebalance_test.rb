require "test_helper"

class PortfolioRebalanceTest < ActiveSupport::TestCase
  setup do
    @portfolio = Portfolio.create!(name: "Investments")
    @first = Stock.create!(symbol: "AAPL", last_price: "100")
    @second = Stock.create!(symbol: "MSFT", last_price: "200")
  end

  test "proposes previously calculated monetary adjustments" do
    hold(@first, "8")
    hold(@second, "1")
    target(@first, "0.5")
    target(@second, "0.5")

    # Total 1000, target 500 each: sell 300 / 100; buy 300 / 200.
    assert_operations [
      operation(@first, "SELL", "3", "300"),
      operation(@second, "BUY", "1.5", "300")
    ], @portfolio.rebalance
  end

  test "balanced portfolios do not generate orders" do
    hold(@first, "5")
    hold(@second, "2.5")
    target(@first, "0.5")
    target(@second, "0.5")

    assert_empty @portfolio.rebalance
  end

  test "sells all of a stock absent from targets and buys a new instrument" do
    hold(@first, "3")
    target(@second, "1")

    assert_operations [
      operation(@first, "SELL", "3", "300"),
      operation(@second, "BUY", "1.5", "300")
    ], @portfolio.rebalance
  end

  test "explicit zero targets cause full liquidation" do
    hold(@first, "3")
    target(@first, "0")
    target(@second, "1")

    assert_operations [
      operation(@first, "SELL", "3", "300"),
      operation(@second, "BUY", "1.5", "300")
    ], @portfolio.rebalance
  end

  test "zero target without a position does not generate an order" do
    hold(@first, "3")
    target(@first, "1")
    target(@second, "0")

    assert_empty @portfolio.rebalance
  end

  test "empty portfolios with a valid target have no capital to redistribute" do
    target(@first, "1")

    assert_empty @portfolio.rebalance
  end

  test "zero quantity positions do not supply capital" do
    hold(@first, "0")
    target(@second, "1")

    assert_empty @portfolio.rebalance
  end

  test "missing targets are explicitly invalid even for an empty portfolio" do
    assert_raises(Portfolio::InvalidAllocationError) { @portfolio.rebalance }
  end

  test "rejects incomplete and excessive targets without normalizing them" do
    hold(@first, "3")
    first_target = target(@first, "0.4")
    second_target = target(@second, "0.5")

    assert_raises(Portfolio::InvalidAllocationError) { @portfolio.rebalance }
    second_target.update!(target_weight: "0.7")
    assert_raises(Portfolio::InvalidAllocationError) { @portfolio.rebalance }
    assert_equal BigDecimal("0.4"), first_target.reload.target_weight
    assert_equal BigDecimal("0.7"), second_target.reload.target_weight
  end

  test "rejects invalid target totals even when no capital is available" do
    target(@first, "0.9")

    assert_raises(Portfolio::InvalidAllocationError) { @portfolio.rebalance }
  end

  test "supports fractional positions and repeating decimal quantities" do
    @first.update!(last_price: "3")
    @second.update!(last_price: "7")
    hold(@first, "1")
    target(@first, "0.5")
    target(@second, "0.5")

    operations = @portfolio.rebalance.index_by { |entry| entry.fetch(:stock_id) }
    sell = operations.fetch(@first.id)
    buy = operations.fetch(@second.id)

    assert_equal operation(@first, "SELL", "0.5", "1.5"), sell
    assert_equal BigDecimal("1.5"), buy.fetch(:amount)
    assert_equal "BUY", buy.fetch(:action)
    assert_equal @second.id, buy.fetch(:stock_id)
    assert_kind_of BigDecimal, buy.fetch(:quantity)
    # 1.5 / 7 repeats: keep decimal precision, without rounding to storage scale.
    assert_operator (buy.fetch(:quantity) * BigDecimal("7") - BigDecimal("1.5")).abs,
      :<=, BigDecimal("1e-24")
    assert_equal sell.fetch(:amount), buy.fetch(:amount)
  end

  test "decimal balanced positions do not generate precision artifacts" do
    @first.update!(last_price: "0.1")
    @second.update!(last_price: "0.3")
    hold(@first, "3")
    hold(@second, "1")
    target(@first, "0.5")
    target(@second, "0.5")

    assert_empty @portfolio.rebalance
  end

  test "small genuine monetary differences are not silently discarded" do
    @first.update!(last_price: "1")
    @second.update!(last_price: "1")
    hold(@first, "1")
    hold(@second, "1")
    target(@first, "0.500000000001")
    target(@second, "0.499999999999")

    assert_operations [
      operation(@first, "BUY", "0.000000000002", "0.000000000002"),
      operation(@second, "SELL", "0.000000000002", "0.000000000002")
    ], @portfolio.rebalance
  end

  test "each run reads fresh positions targets and prices despite loaded associations" do
    first_position = hold(@first, "8")
    hold(@second, "1")
    first_target = target(@first, "0.5")
    second_target = target(@second, "0.5")
    @portfolio.positions.includes(:stock).load
    @portfolio.allocations.includes(:stock).load
    assert_equal BigDecimal("300"), @portfolio.rebalance.first.fetch(:amount)

    @first.update!(last_price: "50")
    assert_operations [
      operation(@first, "SELL", "2", "100"),
      operation(@second, "BUY", "0.5", "100")
    ], @portfolio.rebalance

    first_position.update!(quantity: "4")
    first_target.update!(target_weight: "0.25")
    second_target.update!(target_weight: "0.75")
    assert_operations [
      operation(@first, "SELL", "2", "100"),
      operation(@second, "BUY", "0.5", "100")
    ], @portfolio.rebalance
  end

  test "a price update during calculation only affects the next run" do
    hold(@first, "8")
    hold(@second, "1")
    target(@first, "0.5")
    target(@second, "0.5")
    updated = false
    subscriber = ->(event) do
      if !updated && event.payload[:sql].include?('FROM "stocks"')
        updated = true
        # The batched SELECT already returned its values before this notification.
        # Updating both quotes now simulates a concurrent change after the read.
        @first.update!(last_price: "200")
        @second.update!(last_price: "100")
      end
    end

    result = ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      @portfolio.rebalance
    end

    assert updated
    assert_operations [
      operation(@first, "SELL", "3", "300"),
      operation(@second, "BUY", "1.5", "300")
    ], result
    assert_operations [
      operation(@first, "SELL", "3.75", "750"),
      operation(@second, "BUY", "7.5", "750")
    ], @portfolio.rebalance
  end

  test "uses three reads without N plus one writes or transaction statements" do
    5.times do |index|
      stock = Stock.create!(symbol: "STOCK#{index}", last_price: "100")
      hold(stock, "1")
      target(stock, "0.2")
    end
    queries = []
    subscriber = ->(event) do
      queries << event.payload unless event.payload[:name] == "SCHEMA"
    end

    ApplicationRecord.cache do
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        2.times { assert_empty @portfolio.rebalance }
      end
    end

    assert_equal 6, queries.size
    assert queries.all? { |query| query.fetch(:sql).start_with?("SELECT") }
    assert queries.none? { |query| query[:cached] }
    assert_equal 2, queries.count { |query| query.fetch(:sql).include?('FROM "stocks"') }
  end

  test "does not change persisted holdings targets prices or record counts" do
    hold(@first, "8")
    hold(@second, "1")
    target(@first, "0.5")
    target(@second, "0.5")
    before = persisted_state

    assert_equal 2, @portfolio.rebalance.size
    assert_equal before, persisted_state
  end

  private
    def assert_operations(expected, actual)
      # SQL row order is not a proposal contract. Compare by stock without
      # sorting the algorithm's output or hiding duplicate operations.
      assert_equal expected.size, actual.size
      assert_equal expected.index_by { |entry| entry.fetch(:stock_id) },
        actual.index_by { |entry| entry.fetch(:stock_id) }
    end

    def hold(stock, quantity)
      @portfolio.positions.create!(stock: stock, quantity: quantity)
    end

    def target(stock, weight)
      @portfolio.allocations.create!(stock: stock, target_weight: weight)
    end

    def operation(stock, action, quantity, amount)
      { stock_id: stock.id, symbol: stock.symbol, action: action,
        quantity: BigDecimal(quantity), amount: BigDecimal(amount) }
    end

    def persisted_state
      [ Portfolio, Stock, Position, Allocation ].to_h do |model|
        [ model.name, model.order(:id).map(&:attributes) ]
      end
    end
end
