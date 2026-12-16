require "test_helper"

class StockTest < ActiveSupport::TestCase
  test "normalizes symbols and rejects duplicates" do
    stock = Stock.create!(symbol: " aapl ", last_price: "123.45")

    assert_equal "AAPL", stock.symbol
    duplicate = Stock.new(symbol: "aapl", last_price: "100")
    assert_not duplicate.valid?
    assert duplicate.errors.added?(:symbol, :taken, value: "AAPL")
  end

  test "requires a symbol and a positive numeric price" do
    assert_not Stock.new(symbol: " ", last_price: "10").valid?

    [ nil, "", "invalid", "0", "-0.01" ].each do |price|
      assert_not Stock.new(symbol: "AAPL", last_price: price).valid?, price.inspect
    end
  end

  test "current_price returns the latest stored decimal quote" do
    stock = Stock.create!(symbol: "BRK.B", last_price: "123.123456789012")

    assert_equal BigDecimal("123.123456789012"), stock.reload.current_price
    assert_kind_of BigDecimal, stock.current_price
    stock.update!(last_price: "124.5")
    assert_equal BigDecimal("124.5"), stock.current_price
  end

  test "a stock can exist without portfolios" do
    stock = Stock.create!(symbol: "AAPL", last_price: "100")

    assert_empty stock.portfolios
    assert_empty stock.target_portfolios
    assert stock.destroy
  end

  test "cannot destroy a stock referenced by a position or allocation" do
    portfolio = Portfolio.create!(name: "Investments")
    held = Stock.create!(symbol: "AAPL", last_price: "100")
    targeted = Stock.create!(symbol: "MSFT", last_price: "200")
    portfolio.positions.create!(stock: held, quantity: "1")
    portfolio.allocations.create!(stock: targeted, target_weight: "0.4")

    [ held, targeted ].each do |stock|
      assert_not stock.destroy
      assert stock.errors[:base].present?
      assert Stock.exists?(stock.id)
    end
  end
end
