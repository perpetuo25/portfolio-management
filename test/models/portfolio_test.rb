require "test_helper"

class PortfolioTest < ActiveSupport::TestCase
  test "requires a name but allows empty portfolios and repeated names" do
    assert_not Portfolio.new(name: " ").valid?
    first = Portfolio.create!(name: "Investments")
    assert Portfolio.create!(name: first.name).persisted?
    assert_equal 0, first.total_allocation_weight
    assert_not first.fully_allocated?
  end

  test "evaluates the total without preventing incomplete or excessive distributions" do
    portfolio = Portfolio.create!(name: "Investments")
    first = Stock.create!(symbol: "AAPL", last_price: "100")
    second = Stock.create!(symbol: "MSFT", last_price: "200")
    portfolio.allocations.create!(stock: first, target_weight: "0.4")

    assert_equal BigDecimal("0.4"), portfolio.total_allocation_weight
    assert_not portfolio.fully_allocated?
    allocation = portfolio.allocations.create!(stock: second, target_weight: "0.6")
    assert_equal BigDecimal("1"), portfolio.total_allocation_weight
    assert portfolio.fully_allocated?

    allocation.update!(target_weight: "0.7")
    assert_equal BigDecimal("1.1"), portfolio.total_allocation_weight
    assert_not portfolio.fully_allocated?
    assert portfolio.valid?
  end

  test "held and target instruments are separate collections" do
    portfolio = Portfolio.create!(name: "Investments")
    held = Stock.create!(symbol: "AAPL", last_price: "100")
    targeted = Stock.create!(symbol: "MSFT", last_price: "200")
    position = portfolio.positions.create!(stock: held, quantity: "1")
    allocation = portfolio.allocations.create!(stock: targeted, target_weight: "1")

    assert_equal [ held ], portfolio.stocks.to_a
    assert_equal [ targeted ], portfolio.allocated_stocks.to_a
    assert_equal portfolio, position.portfolio
    assert_equal held, position.stock
    assert_equal portfolio, allocation.portfolio
    assert_equal targeted, allocation.stock
  end

  test "destroy removes owned records and preserves shared instruments" do
    portfolio = Portfolio.create!(name: "Investments")
    stock = Stock.create!(symbol: "AAPL", last_price: "100")
    position = portfolio.positions.create!(stock: stock, quantity: "1")
    allocation = portfolio.allocations.create!(stock: stock, target_weight: "1")
    other = Portfolio.create!(name: "Other investments")
    shared_position = other.positions.create!(stock: stock, quantity: "2")

    portfolio.destroy!

    assert_not Position.exists?(position.id)
    assert_not Allocation.exists?(allocation.id)
    assert Stock.exists?(stock.id)
    assert Position.exists?(shared_position.id)
  end

  test "total value and current weights use market values rather than share counts" do
    portfolio = Portfolio.create!(name: "Investments")
    first = Stock.create!(symbol: "AAPL", last_price: "100")
    second = Stock.create!(symbol: "MSFT", last_price: "400")
    portfolio.positions.create!(stock: first, quantity: "2")
    portfolio.positions.create!(stock: second, quantity: "2")

    assert_equal BigDecimal("1000"), portfolio.total_value
    assert_equal({ first => BigDecimal("0.2"), second => BigDecimal("0.8") }, portfolio.current_weights)
    assert_equal BigDecimal("1"), portfolio.current_weights.values.sum
  end

  test "fractional holdings preserve decimal precision" do
    portfolio = Portfolio.create!(name: "Investments")
    first = Stock.create!(symbol: "AAPL", last_price: "0.1")
    second = Stock.create!(symbol: "MSFT", last_price: "0.2")
    portfolio.positions.create!(stock: first, quantity: "0.3")
    portfolio.positions.create!(stock: second, quantity: "0.35")

    assert_equal BigDecimal("0.10"), portfolio.total_value
    assert_kind_of BigDecimal, portfolio.total_value
    assert_equal({ first => BigDecimal("0.3"), second => BigDecimal("0.7") }, portfolio.current_weights)
    assert portfolio.current_weights.values.all? { |weight| weight.is_a?(BigDecimal) }
  end

  test "an empty portfolio has zero value and undefined current weights" do
    portfolio = Portfolio.create!(name: "Investments")

    assert_equal BigDecimal("0"), portfolio.total_value
    assert_kind_of BigDecimal, portfolio.total_value
    assert_nil portfolio.current_weights
  end

  test "zero quantity positions have undefined weights when total value is zero" do
    portfolio = Portfolio.create!(name: "Investments")
    stock = Stock.create!(symbol: "AAPL", last_price: "100")
    portfolio.positions.create!(stock: stock, quantity: "0")
    portfolio.allocations.create!(stock: stock, target_weight: "1")

    assert_equal BigDecimal("0"), portfolio.total_value
    assert_nil portfolio.current_weights
    assert portfolio.fully_allocated?
  end

  test "zero quantity positions have zero weight in a positive value portfolio" do
    portfolio = Portfolio.create!(name: "Investments")
    first = Stock.create!(symbol: "AAPL", last_price: "100")
    second = Stock.create!(symbol: "MSFT", last_price: "200")
    target_only = Stock.create!(symbol: "NVDA", last_price: "300")
    portfolio.positions.create!(stock: first, quantity: "0")
    portfolio.positions.create!(stock: second, quantity: "1")
    portfolio.allocations.create!(stock: target_only, target_weight: "1")

    assert_equal BigDecimal("200"), portfolio.total_value
    assert_equal({ first => BigDecimal("0"), second => BigDecimal("1") }, portfolio.current_weights)
  end

  test "financial queries reflect updates without modifying holdings" do
    portfolio = Portfolio.create!(name: "Investments")
    stock = Stock.create!(symbol: "AAPL", last_price: "100")
    position = portfolio.positions.create!(stock: stock, quantity: "1.5")
    portfolio.allocations.create!(stock: stock, target_weight: "1")
    holdings = portfolio.positions.map(&:attributes)
    targets = portfolio.allocations.map(&:attributes)

    assert_equal BigDecimal("150"), portfolio.total_value
    stock.update!(last_price: "200")
    assert_equal BigDecimal("300"), portfolio.total_value
    assert_equal({ stock => BigDecimal("1") }, portfolio.current_weights)
    assert_equal holdings, portfolio.positions.reload.map(&:attributes)
    assert_equal targets, portfolio.allocations.reload.map(&:attributes)

    position.update!(quantity: "2")
    assert_equal BigDecimal("400"), portfolio.total_value
  end

  test "target allocation requires exactly one without floating point tolerance" do
    portfolio = Portfolio.create!(name: "Investments")
    [ [ "AAPL", "0.1" ], [ "MSFT", "0.2" ], [ "NVDA", "0.7" ] ].each do |symbol, weight|
      stock = Stock.create!(symbol: symbol, last_price: "100")
      portfolio.allocations.create!(stock: stock, target_weight: weight)
    end

    assert_equal BigDecimal("1"), portfolio.total_allocation_weight
    assert portfolio.fully_allocated?
    allocation = portfolio.allocations.last
    allocation.update!(target_weight: "0.699999999999")
    assert_not portfolio.fully_allocated?
    allocation.update!(target_weight: "0.700000000001")
    assert_not portfolio.fully_allocated?
  end

  test "financial calculations load stocks in a fixed number of queries" do
    portfolio = Portfolio.create!(name: "Investments")
    5.times do |index|
      stock = Stock.create!(symbol: "STOCK#{index}", last_price: "100")
      portfolio.positions.create!(stock: stock, quantity: "1")
    end

    [ :total_value, :current_weights ].each do |method|
      queries = []
      subscriber = ->(event) do
        sql = event.payload[:sql]
        queries << sql if event.payload[:name] != "SCHEMA" && sql.match?(/\ASELECT\b/i)
      end

      ApplicationRecord.uncached do
        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
          Portfolio.find(portfolio.id).public_send(method)
        end
      end

      # One portfolio query, one positions query and one batched stocks query.
      assert_equal 3, queries.size, "#{method}: #{queries.join("\n")}"
      assert_equal 1, queries.count { |sql| sql.include?('FROM "stocks"') }
    end
  end
end
