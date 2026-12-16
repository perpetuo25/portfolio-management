require "application_system_test_case"

class PortfolioDashboardSystemTest < ApplicationSystemTestCase
  setup do
    @portfolio = Portfolio.create!(name: "Interactive portfolio")
    @first = Stock.create!(symbol: "AAPL", last_price: "100")
    @second = Stock.create!(symbol: "MSFT", last_price: "200")
    @third = Stock.create!(symbol: "AMZN", last_price: "50")
    @portfolio.positions.create!(stock: @first, quantity: "8")
    @portfolio.positions.create!(stock: @second, quantity: "1")
    [ [ @first, "0.4" ], [ @second, "0.4" ], [ @third, "0.2" ] ].each do |stock, weight|
      @portfolio.allocations.create!(stock: stock, target_weight: weight)
    end
  end

  test "edit save and calculate through Turbo without stale recommendations" do
    page.current_window.resize_to(1440, 1400)
    visit portfolio_path(@portfolio)
    assert_selector "#portfolio-value", text: "$1,000.00"
    assert_selector ".donut", count: 2
    click_button "Calculate rebalance"
    assert_selector ".trades-table tbody tr", count: 3
    assert_selector "#total-buys", text: "$400.00"

    fill_in "AAPL current price", with: "125"
    assert_text "Unsaved changes"
    assert_button "Calculate rebalance", disabled: true
    assert_no_selector ".trades-table"
    click_button "Save changes"
    assert_text "Changes saved."
    assert_selector "#portfolio-value", text: "$1,200.00"
    assert_no_text "Unsaved changes"
    assert_button "Calculate rebalance", disabled: false
    assert_no_selector ".trades-table"

    click_button "Calculate rebalance"
    assert_selector "#total-buys", text: "$520.00"
    assert_selector "#total-sells", text: "$520.00"
    assert_equal BigDecimal("8"), @portfolio.positions.find_by!(stock: @first).quantity
    if ENV["CAPTURE_DASHBOARD"]
      page.execute_script("window.scrollTo(0, 0)")
      save_screenshot(Rails.root.join("tmp/screenshots/dashboard-desktop.png"))
    end
  end

  test "invalid target set keeps inputs and shows an atomic update error" do
    visit portfolio_path(@portfolio)
    fill_in "AAPL current price", with: "125"
    fill_in "AAPL target percentage", with: "39"
    click_button "Save changes"

    assert_selector "[role=alert]", text: "Changes were not saved."
    assert_field "AAPL current price", with: "125"
    assert_field "AAPL target percentage", with: "39"
    assert_selector "#portfolio-value", text: "$1,000.00"
    assert_button "Calculate rebalance", disabled: true
    assert_equal BigDecimal("100"), @first.reload.current_price
    assert_equal BigDecimal("0.4"), @portfolio.allocations.find_by!(stock: @first).target_weight
  end

  test "mobile layout confines horizontal overflow to the holdings table" do
    # Chrome's desktop window has a minimum width; device emulation exercises
    # the actual 390px CSS viewport instead of silently testing a wider one.
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
      width: 390, height: 844, deviceScaleFactor: 1, mobile: true)
    visit portfolio_path(@portfolio)

    assert_selector "h1", text: @portfolio.name
    assert_selector ".donut", count: 2
    assert_equal 390, page.evaluate_script("window.innerWidth")
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth"),
      "The page itself must not scroll horizontally"
    click_button "Calculate rebalance"
    assert_selector ".trades-table tbody tr", count: 3
    if ENV["CAPTURE_DASHBOARD"]
      page.execute_script("window.scrollTo(0, 0)")
      save_screenshot(Rails.root.join("tmp/screenshots/dashboard-mobile.png"))
    end
  end
end
