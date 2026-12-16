require "application_system_test_case"

class DemoPortfolioSystemTest < ApplicationSystemTestCase
  test "seeded portfolio is reachable from the homepage and calculates trades without changing holdings" do
    Rails.application.load_seed
    portfolio = Portfolio.demo.sole
    before = portfolio.positions.order(:id).map(&:attributes)

    visit root_path

    assert_current_path portfolio_path(portfolio)
    assert_selector "h1", text: "Core investment portfolio"
    assert_text "Fictional prices"
    assert_selector "#portfolio-value", text: "$5,903.50"
    assert_selector ".holdings-table tbody tr", count: 5
    click_button "Calculate rebalance"
    assert_selector ".trades-table tbody tr", count: 5
    assert_selector ".trade-buy", count: 2
    assert_selector ".trade-sell", count: 3
    assert_selector "#total-buys", text: "$1,536.58"
    assert_selector "#total-sells", text: "$1,536.58"
    assert_equal before, portfolio.positions.order(:id).map(&:attributes)
  end
end
