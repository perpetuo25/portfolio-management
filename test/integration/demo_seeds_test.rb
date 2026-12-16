require "test_helper"

class DemoSeedsTest < ActionDispatch::IntegrationTest
  test "fresh seeds provide a deterministic unbalanced five instrument portfolio" do
    Rails.application.load_seed
    portfolio = Portfolio.demo.sole

    assert_equal "Core investment portfolio", portfolio.name
    assert_equal 5, Stock.count
    assert_equal 4, portfolio.positions.count
    assert_equal 4, portfolio.allocations.count
    assert_equal BigDecimal("5903.5"), portfolio.total_value
    assert portfolio.fully_allocated?

    operations = portfolio.rebalance.index_by { |operation| operation.fetch(:symbol) }
    expected = {
      "AAPL" => [ "SELL", "870.125" ], "MSFT" => [ "SELL", "141.45" ],
      "NVDA" => [ "BUY", "355.875" ], "GOOGL" => [ "SELL", "525" ],
      "AMZN" => [ "BUY", "1180.7" ]
    }
    assert_equal expected.keys.sort, operations.keys.sort
    expected.each do |symbol, (action, amount)|
      assert_equal action, operations.fetch(symbol).fetch(:action)
      assert_equal BigDecimal(amount), operations.fetch(symbol).fetch(:amount)
    end
    assert_equal BigDecimal("3"), operations.fetch("GOOGL").fetch(:quantity)
    assert_equal({ "BUY" => BigDecimal("1536.575"), "SELL" => BigDecimal("1536.575") },
      portfolio.trade_totals(operations.values))
  end

  test "repeating seeds preserves all records timestamps and user edits including a renamed demo" do
    Rails.application.load_seed
    portfolio = Portfolio.demo.sole
    stock = Stock.find_by!(symbol: "AAPL")
    portfolio.update!(name: "My edited demo")
    stock.update!(last_price: "777.123")
    portfolio.positions.find_by!(stock: stock).update!(quantity: "1.25")
    portfolio.allocations.find_by!(stock: stock).update!(target_weight: "0.1")
    before = persisted_state

    2.times do
      Rails.application.load_seed
      assert_equal before, persisted_state
    end
    assert_equal portfolio.id, Portfolio.demo.sole.id
    assert_equal "My edited demo", portfolio.reload.name
  end

  test "seeds do not recreate relationships deliberately removed from the demo" do
    Rails.application.load_seed
    portfolio = Portfolio.demo.sole
    stock = Stock.find_by!(symbol: "AAPL")
    portfolio.positions.find_by!(stock: stock).destroy!
    portfolio.allocations.find_by!(stock: stock).destroy!
    before = persisted_state

    Rails.application.load_seed

    assert_equal before, persisted_state
  end

  test "seeds preserve a preexisting quote shared with another portfolio" do
    stock = Stock.create!(symbol: "AAPL", last_price: "123.456")
    other = Portfolio.create!(name: "Personal investments")
    position = other.positions.create!(stock: stock, quantity: "2.5")
    before = position.attributes

    Rails.application.load_seed

    assert_equal BigDecimal("123.456"), stock.reload.current_price
    assert_equal before, position.reload.attributes
    assert_equal 1, Stock.where(symbol: "AAPL").count
    assert_equal stock.id, Portfolio.demo.sole.positions.joins(:stock).find_by!(stocks: { symbol: "AAPL" }).stock_id
  end

  test "adopts the earlier named demo without resetting its contents" do
    legacy = Portfolio.create!(name: "Core investment portfolio")
    stock = Stock.create!(symbol: "AAPL", last_price: "99")
    position = legacy.positions.create!(stock: stock, quantity: "3")
    allocation = legacy.allocations.create!(stock: stock, target_weight: "1")
    before = [ stock.attributes, position.attributes, allocation.attributes ]

    2.times { Rails.application.load_seed }

    assert_equal legacy.id, Portfolio.demo.sole.id
    assert_equal 1, Portfolio.count
    assert_equal before, [ stock.reload.attributes, position.reload.attributes, allocation.reload.attributes ]
  end

  test "homepage prioritizes the demo even when another portfolio was created first" do
    other = Portfolio.create!(name: "Existing personal portfolio")
    Rails.application.load_seed
    demo = Portfolio.demo.sole
    assert_operator other.id, :<, demo.id

    get root_path

    assert_redirected_to portfolio_path(demo)
    follow_redirect!
    assert_response :success
    assert_select "h1", demo.name
    assert_select ".demo-price-note", /Fictional prices/
    assert_select ".holdings-table tbody tr", count: 5
  end

  test "the database rejects duplicate demo identifiers" do
    Rails.application.load_seed
    duplicate = Portfolio.new(name: "Another demo", seed_key: Portfolio::DEMO_SEED_KEY)
    assert_not duplicate.valid?

    assert_raises(ActiveRecord::RecordNotUnique) do
      Portfolio.transaction(requires_new: true) { duplicate.save!(validate: false) }
    end
  end

  private
    def persisted_state
      [ Portfolio, Stock, Position, Allocation ].to_h do |model|
        [ model.name, model.order(:id).map(&:attributes) ]
      end
    end
end
