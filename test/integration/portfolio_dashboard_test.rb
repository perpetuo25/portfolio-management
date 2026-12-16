require "test_helper"

class PortfolioDashboardTest < ActionDispatch::IntegrationTest
  setup do
    @portfolio = Portfolio.create!(name: "Test investment portfolio")
    @stocks = [ [ "AAPL", "100", "8", "0.4" ], [ "MSFT", "200", "1", "0.4" ], [ "AMZN", "50", nil, "0.2" ] ].map do |symbol, price, quantity, weight|
      stock = Stock.create!(symbol: symbol, last_price: price)
      @portfolio.positions.create!(stock: stock, quantity: quantity) if quantity
      @portfolio.allocations.create!(stock: stock, target_weight: weight)
      stock
    end
  end

  test "root opens the first available portfolio" do
    get root_path
    assert_redirected_to portfolio_path(@portfolio)
    follow_redirect!
    assert_response :success
  end

  test "dashboard renders English totals accessible donuts and editable held and target stocks" do
    get portfolio_path(@portfolio)

    assert_response :success
    assert_select "html[lang=en]"
    assert_select "turbo-frame#portfolio_dashboard"
    assert_select "h1", @portfolio.name
    assert_select "#portfolio-value", "$1,000.00"
    assert_select ".donut[role=img]", count: 2
    assert_select ".holdings-table tbody tr", count: 3
    assert_select "input[aria-label='AMZN shares'][value='0.0']"
    assert_select "form[action=?][method=post]", portfolio_path(@portfolio)
    assert_select "form[action=?]", rebalance_portfolio_path(@portfolio)
    assert_select ".trades-table", count: 0
  end

  test "a complete edit saves prices quantities and the whole target then redirects" do
    rows = holding_inputs
    rows.first[:last_price] = "125"
    rows.first[:quantity] = "4"
    rows.first[:target_percentage] = "20"
    rows.last[:target_percentage] = "40"

    patch portfolio_path(@portfolio), params: { portfolio: { holdings: rows } }

    assert_response :see_other
    assert_redirected_to portfolio_path(@portfolio)
    follow_redirect!
    assert_select ".message-success", /Changes saved/
    assert_select "#portfolio-value", "$700.00"
    assert_select ".trades-table", count: 0
    assert_equal BigDecimal("125"), @stocks.first.reload.current_price
    assert_equal BigDecimal("0.2"), @portfolio.allocations.find_by!(stock: @stocks.first).target_weight
    assert_equal BigDecimal("0.4"), @portfolio.allocations.find_by!(stock: @stocks.last).target_weight
  end

  test "invalid aggregate returns 422 retaining submitted inputs without partial writes" do
    before = persisted_state
    rows = holding_inputs
    rows.first[:last_price] = "123"
    rows.first[:target_percentage] = "39"

    patch portfolio_path(@portfolio), params: { portfolio: { holdings: rows } },
      headers: { "Turbo-Frame" => "portfolio_dashboard" }

    assert_response :unprocessable_entity
    assert_select "turbo-frame#portfolio_dashboard"
    assert_select "[role=alert]", /Changes were not saved/
    assert_select "#price_#{@stocks.first.id}[value='123']"
    assert_select "#target_#{@stocks.first.id}[value='39']"
    assert_equal before, persisted_state
  end

  test "invalid price or quantity does not save earlier valid changes" do
    [ [ :last_price, "0" ], [ :quantity, "-2" ], [ :last_price, "1000000000000" ],
      [ :last_price, "0.0000000000001" ], [ :last_price, "999999999999.9999999999999" ],
      [ :quantity, "999999999999.9999999999999" ] ].each do |field, value|
      before = persisted_state
      rows = holding_inputs
      rows.first[:quantity] = "2"
      rows.last[field] = value

      patch portfolio_path(@portfolio), params: { portfolio: { holdings: rows } }

      assert_response :unprocessable_entity
      assert_select "[role=alert]", /Changes were not saved/
      assert_equal before, persisted_state
    end
  end

  test "cannot include a stock unrelated to the current portfolio" do
    other = Stock.create!(symbol: "OTHER", last_price: "10")
    before = persisted_state
    rows = holding_inputs
    rows.last[:stock_id] = other.id.to_s

    patch portfolio_path(@portfolio), params: { portfolio: { holdings: rows } }

    assert_response :unprocessable_entity
    assert_equal before, persisted_state
  end

  test "calculate renders existing rebalance output and totals without persisting trades" do
    expected = @portfolio.rebalance
    before = persisted_state

    post rebalance_portfolio_path(@portfolio), headers: { "Turbo-Frame" => "portfolio_dashboard" }

    assert_response :success
    assert_select "turbo-frame#portfolio_dashboard"
    assert_select ".trades-table tbody tr", count: expected.size
    expected.each do |operation|
      selector = ".trades-table tr[data-stock-id='#{operation.fetch(:stock_id)}'][data-action='#{operation.fetch(:action)}']"
      assert_select selector do
        assert_select "th", operation.fetch(:symbol)
        assert_select "td[title=?]", operation.fetch(:quantity).to_s("F")
        assert_select "td[title=?]", operation.fetch(:amount).to_s("F")
      end
    end
    assert_select "#total-buys", "$400.00"
    assert_select "#total-sells", "$400.00"
    assert_equal before, persisted_state
  end

  test "the dashboard uses the proposal snapshot even if prices change after the batch is read" do
    stock_reads = 0
    subscriber = ->(event) do
      if event.payload[:name] == "Stock Load"
        stock_reads += 1
        @stocks.first.update!(last_price: "200") if stock_reads == 1
      end
    end

    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      post rebalance_portfolio_path(@portfolio)
    end

    assert_response :success
    assert_equal 1, stock_reads, "The rendered valuation must not fetch a second batch of quotes"
    assert_select "#portfolio-value", "$1,000.00"
    assert_select "#price_#{@stocks.first.id}[value='100.0']"
    assert_select "#total-buys", "$400.00"
    assert_select "#total-sells", "$400.00"

    post rebalance_portfolio_path(@portfolio)

    assert_response :success
    assert_select "#portfolio-value", "$1,800.00"
    assert_select "#price_#{@stocks.first.id}[value='200.0']"
    assert_select "#total-buys", "$880.00"
    assert_select "#total-sells", "$880.00"
  end

  test "persistent missing prices render a clear error without retrying valuation" do
    before = persisted_state

    with_unavailable_quotes do |reads|
      get portfolio_path(@portfolio)

      assert_response :unprocessable_entity
      assert_equal 1, reads.size
      assert_select "turbo-frame#portfolio_dashboard"
      assert_select "[role=alert]", /Unable to value this portfolio/
      assert_select "a[href=?]", portfolio_path(@portfolio), text: "Reload portfolio"
      assert_select ".summary-grid", count: 0

      post rebalance_portfolio_path(@portfolio), headers: { "Turbo-Frame" => "portfolio_dashboard" }

      assert_response :unprocessable_entity
      assert_equal 2, reads.size, "Each request should attempt valuation once, including the error path"
      assert_select "turbo-frame#portfolio_dashboard"
      assert_select "[role=alert]", /Unable to value this portfolio/
      assert_select ".trades-table", count: 0
    end

    assert_equal before, persisted_state
    get portfolio_path(@portfolio)
    assert_response :success
  end

  test "balanced portfolios get a clear message" do
    @portfolio.positions.find_by!(stock: @stocks.first).update!(quantity: "4")
    @portfolio.positions.find_by!(stock: @stocks.second).update!(quantity: "2")
    @portfolio.positions.create!(stock: @stocks.last, quantity: "4")

    post rebalance_portfolio_path(@portfolio)

    assert_response :success
    assert_select "[role=status]", /Your portfolio is already balanced/
    assert_select "#total-buys", "$0.00"
    assert_select "#total-sells", "$0.00"
    assert_select ".trades-table", count: 0
  end

  test "no capital has a distinct message and an empty current chart" do
    @portfolio.positions.update_all(quantity: 0)

    post rebalance_portfolio_path(@portfolio)

    assert_response :success
    assert_select "[role=status]", /No invested capital to rebalance/
    assert_select "#current-allocation .chart-note", "No invested capital"
  end

  test "invalid targets are not normalized in charts or calculation" do
    @portfolio.allocations.first.update!(target_weight: "0.9")

    get portfolio_path(@portfolio)
    assert_response :success
    assert_select "#target-allocation .chart-note", "Target must total 100%"
    assert_select "button[disabled]", "Calculate rebalance"

    post rebalance_portfolio_path(@portfolio)
    assert_response :unprocessable_entity
    assert_select "[role=alert]", /Unable to calculate rebalance/
    assert_select ".trades-table", count: 0
  end

  test "missing portfolios return 404" do
    get portfolio_path(0)
    assert_response :not_found
  end

  test "malformed holdings payload returns 400 instead of attempting a partial edit" do
    before = persisted_state

    patch portfolio_path(@portfolio), params: { portfolio: { holdings: "invalid" } }

    assert_response :bad_request
    assert_equal before, persisted_state
  end

  test "malformed portfolio containers return 400 without writes" do
    before = persisted_state
    [ "invalid", [ "invalid" ], 123, true, nil, {} ].each do |container|
      patch portfolio_path(@portfolio), params: { portfolio: container }, as: :json

      assert_response :bad_request
      assert_equal before, persisted_state
    end
  end

  test "a holdings object is rejected instead of being interpreted as an array" do
    before = persisted_state

    patch portfolio_path(@portfolio), params: { portfolio: { holdings: { "0" => holding_inputs.first } } }, as: :json

    assert_response :bad_request
    assert_equal before, persisted_state
  end

  test "overprecise targets return 422 and preserve all submitted and stored values" do
    before = persisted_state
    rows = holding_inputs
    rows.first[:last_price] = "125"
    rows.first[:target_percentage] = "39.9999999999999"

    patch portfolio_path(@portfolio), params: { portfolio: { holdings: rows } }

    assert_response :unprocessable_entity
    assert_select "[role=alert]", /at most 10 decimal places/
    assert_select "#target_#{@stocks.first.id}[value='39.9999999999999']"
    assert_select "#price_#{@stocks.first.id}[value='125']"
    assert_equal before, persisted_state
  end

  private
    def with_unavailable_quotes
      # Simulate an unavailable price through the public quote API rather than
      # weakening database constraints. Restore it even if an assertion fails.
      original = Stock.instance_method(:current_price)
      reads = []
      Stock.define_method(:current_price) do
        reads << id
        nil
      end
      yield reads
    ensure
      Stock.define_method(:current_price, original)
    end

    def holding_inputs
      @stocks.map.with_index do |stock, index|
        { stock_id: stock.id.to_s, last_price: stock.last_price.to_s("F"),
          quantity: [ "8", "1", "0" ][index], target_percentage: [ "40", "40", "20" ][index] }
      end
    end

    def persisted_state
      [ Portfolio, Stock, Position, Allocation ].to_h do |model|
        [ model.name, model.order(:id).map(&:attributes) ]
      end
    end
end
