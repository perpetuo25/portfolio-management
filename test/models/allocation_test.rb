require "test_helper"

class AllocationTest < ActiveSupport::TestCase
  setup do
    @portfolio = Portfolio.create!(name: "Investments")
    @stock = Stock.create!(symbol: "AAPL", last_price: "100")
  end

  test "a target allocation can exist without a position" do
    allocation = @portfolio.allocations.create!(stock: @stock, target_weight: "0.40")

    assert_equal BigDecimal("0.4"), allocation.reload.target_weight
    assert_empty @portfolio.positions
    assert_equal [ @stock ], @portfolio.allocated_stocks.to_a
    assert_equal [ @portfolio ], @stock.target_portfolios.to_a
  end

  test "requires associations and a numeric weight between zero and one" do
    assert_not Allocation.new(stock: @stock, target_weight: "0.4").valid?
    assert_not @portfolio.allocations.build(target_weight: "0.4").valid?

    [ nil, "", "invalid", "-0.01", "1.01" ].each do |weight|
      allocation = @portfolio.allocations.build(stock: @stock, target_weight: weight)
      assert_not allocation.valid?, weight.inspect
      assert allocation.errors[:target_weight].present?
    end

    [ "0", "1" ].each do |weight|
      assert @portfolio.allocations.build(stock: @stock, target_weight: weight).valid?
    end
  end

  test "uniqueness is scoped to the portfolio" do
    @portfolio.allocations.create!(stock: @stock, target_weight: "0.4")
    duplicate = @portfolio.allocations.build(stock: @stock, target_weight: "0.6")

    assert_not duplicate.valid?
    assert duplicate.errors[:stock_id].present?

    other = Portfolio.create!(name: "Other investments")
    assert other.allocations.create!(stock: @stock, target_weight: "1").persisted?
  end
end
