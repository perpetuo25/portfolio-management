class Allocation < ApplicationRecord
  belongs_to :portfolio
  belongs_to :stock

  validates :stock_id, uniqueness: { scope: :portfolio_id }
  # Weights are fractions of portfolio value: 0.40 means 40%.
  # The total belongs to Portfolio; validating it here would prevent editing
  # individual rows before the complete distribution is ready.
  validates :target_weight, presence: true,
    numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1 }
end
