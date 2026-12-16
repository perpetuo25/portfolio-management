class Stock < ApplicationRecord
  has_many :positions, dependent: :restrict_with_error
  has_many :portfolios, through: :positions

  has_many :allocations, dependent: :restrict_with_error
  has_many :target_portfolios, through: :allocations, source: :portfolio

  normalizes :symbol, with: ->(symbol) { symbol.strip.upcase }

  validates :symbol, presence: true, uniqueness: true
  validates :last_price, presence: true,
    numericality: { greater_than: 0, less_than: BigDecimal("1e12") }
  validate :stored_price_fits

  # The latest supplied quote, not a request to an external pricing service.
  def current_price
    last_price
  end

  private
    def stored_price_fits
      # Also check the cast decimal: a positive input can round to zero, or a
      # value below the upper bound can round beyond the column's capacity.
      return if last_price.nil? || errors[:last_price].any?
      return if last_price.finite? && last_price.positive? && last_price < BigDecimal("1e12")

      errors.add(:last_price, "must remain positive and below 1 trillion at 12 decimal places")
    end
end
