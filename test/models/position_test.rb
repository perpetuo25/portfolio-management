require "test_helper"

class PositionTest < ActiveSupport::TestCase
  setup do
    @portfolio = Portfolio.create!(name: "Investments")
    @stock = Stock.create!(symbol: "AAPL", last_price: "123.45")
  end

  test "market_value uses fractional quantity and the current price" do
    position = @portfolio.positions.create!(stock: @stock, quantity: "1.25")

    assert_equal BigDecimal("154.3125"), position.reload.market_value
    assert_kind_of BigDecimal, position.market_value
    @stock.update!(last_price: "200")
    assert_equal BigDecimal("250"), position.reload.market_value
  end

  test "requires both associations and a nonnegative numeric quantity" do
    assert_not Position.new(stock: @stock, quantity: "1").valid?
    assert_not @portfolio.positions.build(quantity: "1").valid?

    [ nil, "", "invalid", "-0.1" ].each do |quantity|
      position = @portfolio.positions.build(stock: @stock, quantity: quantity)
      assert_not position.valid?, quantity.inspect
      assert position.errors[:quantity].present?
    end

    position = @portfolio.positions.create!(stock: @stock, quantity: "0")
    assert_equal BigDecimal("0"), position.market_value
  end

  test "one position per stock per portfolio but stocks can be shared" do
    @portfolio.positions.create!(stock: @stock, quantity: "1")
    duplicate = @portfolio.positions.build(stock: @stock, quantity: "2")

    assert_not duplicate.valid?
    assert duplicate.errors[:stock_id].present?

    other = Portfolio.create!(name: "Other investments")
    other.positions.create!(stock: @stock, quantity: "2")
    assert_equal [ @portfolio, other ].sort_by(&:id), @stock.portfolios.order(:id).to_a
    assert_equal BigDecimal("1"), @portfolio.positions.first.quantity
    assert_equal BigDecimal("2"), other.positions.first.quantity
  end
end
