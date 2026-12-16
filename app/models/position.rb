class Position < ApplicationRecord
  belongs_to :portfolio
  belongs_to :stock

  validates :stock_id, uniqueness: { scope: :portfolio_id }
  validates :quantity, presence: true,
    numericality: { greater_than_or_equal_to: 0, less_than: BigDecimal("1e12") }
  validate :stored_quantity_fits

  def market_value
    quantity * stock.current_price
  end

  private
    def stored_quantity_fits
      # Validate the stored representation as well as the original numeric input
      # so rounding at the column boundary produces a validation error, not SQL failure.
      return if quantity.nil? || errors[:quantity].any?
      return if quantity.finite? && quantity >= 0 && quantity < BigDecimal("1e12")

      errors.add(:quantity, "must remain nonnegative and below 1 trillion at 12 decimal places")
    end
end
