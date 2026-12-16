require "test_helper"

class PortfolioEditingTest < ActiveSupport::TestCase
  setup do
    @portfolio = Portfolio.create!(name: "Editable portfolio")
    @stocks = [ [ "AAPL", "100", "2", "0.4" ], [ "MSFT", "200", "1", "0.4" ], [ "AMZN", "50", nil, "0.2" ] ].map do |symbol, price, quantity, weight|
      stock = Stock.create!(symbol: symbol, last_price: price)
      @portfolio.positions.create!(stock: stock, quantity: quantity) if quantity
      @portfolio.allocations.create!(stock: stock, target_weight: weight)
      stock
    end
    @rows = @stocks.map.with_index do |stock, index|
      { stock_id: stock.id.to_s, last_price: stock.last_price.to_s("F"),
        quantity: index == 2 ? "0" : "3", target_percentage: [ "20", "30", "50" ][index] }
    end
  end

  test "saves a valid complete distribution atomically with prices and quantities" do
    @rows.first[:last_price] = "125.123456789012"
    @rows.last[:quantity] = "0.25"

    assert @portfolio.update_holdings(@rows), @portfolio.errors.full_messages.join(", ")
    assert_equal BigDecimal("125.123456789012"), @stocks.first.reload.current_price
    assert_equal BigDecimal("0.25"), @portfolio.positions.find_by!(stock: @stocks.last).quantity
    assert_equal BigDecimal("0.2"), @portfolio.allocations.find_by!(stock: @stocks.first).target_weight
    assert_equal BigDecimal("0.3"), @portfolio.allocations.find_by!(stock: @stocks.second).target_weight
    assert_equal BigDecimal("0.5"), @portfolio.allocations.find_by!(stock: @stocks.last).target_weight
    assert @portfolio.fully_allocated?
  end

  test "a bad row prevents all stock position and allocation changes" do
    @rows.first[:last_price] = "125"
    @rows.last[:quantity] = "-1"
    before = persisted_state

    assert_not @portfolio.update_holdings(@rows)
    assert_match "Quantity", @portfolio.errors.full_messages.join
    assert_equal before, persisted_state
  end

  test "an invalid aggregate rejects the whole edit while individual weights remain valid" do
    @rows.first[:target_percentage] = "19"
    before = persisted_state

    assert_not @portfolio.update_holdings(@rows)
    assert_match "sum to 1", @portfolio.errors.full_messages.join
    assert_equal before, persisted_state
  end

  test "rejects excess target precision before rounding can make the total valid" do
    @rows.first[:last_price] = "125"
    @rows.first[:target_percentage] = "19.9999999999999"
    before = persisted_state

    assert_not @portfolio.update_holdings(@rows)
    assert_match "at most 10 decimal places", @portfolio.errors.full_messages.join
    assert_equal before, persisted_state
  end

  test "rejects overprecise percentages even if their unrounded sum is exactly 100" do
    @rows.first[:target_percentage] = "20.00000000001"
    @rows.second[:target_percentage] = "29.99999999999"
    before = persisted_state

    assert_not @portfolio.update_holdings(@rows)
    assert_match "at most 10 decimal places", @portfolio.errors.full_messages.join
    assert_equal before, persisted_state
  end

  test "accepts exactly representable percentages at the ten decimal place limit" do
    @rows.first[:target_percentage] = "20.0000000001"
    @rows.second[:target_percentage] = "29.9999999999"
    @rows.last[:target_percentage] = "50.00000000000"

    assert @portfolio.update_holdings(@rows), @portfolio.errors.full_messages.join(", ")
    assert_equal BigDecimal("0.200000000001"), @portfolio.allocations.find_by!(stock: @stocks.first).target_weight
    assert_equal BigDecimal("0.299999999999"), @portfolio.allocations.find_by!(stock: @stocks.second).target_weight
    assert @portfolio.fully_allocated?
  end

  test "blank malformed nonfinite and out of range percentages are rejected without writes" do
    [ "", "invalid", "NaN", "Infinity", "-1", "101" ].each do |percentage|
      @rows.last[:target_percentage] = percentage
      before = persisted_state

      assert_not @portfolio.update_holdings(@rows), percentage.inspect
      assert_equal before, persisted_state
    end
  end

  test "rejects missing duplicated or unrelated instruments" do
    unrelated = Stock.create!(symbol: "OTHER", last_price: "10")
    [ @rows.drop(1), @rows + [ @rows.first ], @rows + [ @rows.first.merge(stock_id: unrelated.id.to_s) ] ].each do |rows|
      before = persisted_state

      assert_not @portfolio.update_holdings(rows)
      assert_equal before, persisted_state
    end
  end

  test "zero inputs do not create an unnecessary position or prevent explicit zero targets" do
    @rows.first[:target_percentage] = "0"
    @rows.second[:target_percentage] = "50"

    assert @portfolio.update_holdings(@rows)
    assert_not @portfolio.positions.exists?(stock: @stocks.last)
    assert_equal BigDecimal("0"), @portfolio.allocations.find_by!(stock: @stocks.first).target_weight
  end

  test "financial snapshot contains held and target instruments with consistent decimal weights" do
    snapshot = @portfolio.financial_snapshot
    rows = snapshot.fetch(:rows).index_by { |row| row.fetch(:symbol) }

    assert_equal BigDecimal("400"), snapshot.fetch(:total_value)
    assert_equal BigDecimal("1"), snapshot.fetch(:target_total)
    assert_equal BigDecimal("200"), rows.fetch("AAPL").fetch(:market_value)
    assert_equal BigDecimal("0.5"), rows.fetch("AAPL").fetch(:current_weight)
    assert_equal BigDecimal("0"), rows.fetch("AMZN").fetch(:quantity)
    assert_equal BigDecimal("0"), rows.fetch("AMZN").fetch(:current_weight)
    assert_equal BigDecimal("0.2"), rows.fetch("AMZN").fetch(:target_weight)
  end

  private
    def persisted_state
      [ Stock, Position, Allocation ].to_h do |model|
        [ model.name, model.order(:id).map(&:attributes) ]
      end
    end
end
