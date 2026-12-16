class PortfoliosController < ApplicationController
  before_action :set_portfolio, only: [ :show, :update, :rebalance ]
  rescue_from Portfolio::InvalidPriceError, with: :render_price_error

  def index
    portfolio = Portfolio.demo.first || Portfolio.order(:id).first
    redirect_to portfolio_path(portfolio) if portfolio
  end

  def show
    load_dashboard
  end

  def update
    @holding_inputs = holding_params

    if @portfolio.update_holdings(@holding_inputs)
      redirect_to portfolio_path(@portfolio), status: :see_other,
        notice: "Changes saved. Calculate a new rebalance proposal."
    else
      load_dashboard
      render :show, status: :unprocessable_entity
    end
  end

  def rebalance
    @operations = @portfolio.rebalance { |snapshot| @snapshot = snapshot }
    @trade_totals = @portfolio.trade_totals(@operations)
    render :show
  rescue Portfolio::InvalidAllocationError => error
    @rebalance_error = error.message
    load_dashboard
    render :show, status: :unprocessable_entity
  end

  private
    def holding_params
      rows = params.expect(portfolio: [
        holdings: [ [ :stock_id, :last_price, :quantity, :target_percentage ] ]
      ])[:holdings]
      raise ActionController::BadRequest, "Holdings must be an array" unless rows.is_a?(Array)

      rows.map(&:to_h)
    end

    def set_portfolio
      @portfolio = Portfolio.find(params[:id])
    end

    def load_dashboard
      @snapshot = @portfolio.financial_snapshot
    end

    def render_price_error(error)
      @price_error = error.message
      # Do not retry financial_snapshot: it depends on the same missing quote.
      render :price_error, status: :unprocessable_entity
    end
end
