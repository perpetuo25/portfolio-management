# All prices below are fictional, fixed USD inputs for this exercise. There are
# no external market-data requests. Existing quotes and user edits take priority.
#
# Create the entire example atomically, once. Later runs do not reset names,
# quotes, quantities or targets, and do not recreate relationships a user removed.
Portfolio.transaction do
  portfolio = Portfolio.demo.first

  # Adopt the demo created by earlier versions of these seeds, without resetting
  # its data. Future runs use the stable key even if the portfolio is renamed.
  unless portfolio
    portfolio = Portfolio.where(seed_key: nil, name: "Core investment portfolio").order(:id).first
    portfolio&.update!(seed_key: Portfolio::DEMO_SEED_KEY)
  end

  unless portfolio
    portfolio = Portfolio.create!(name: "Core investment portfolio", seed_key: Portfolio::DEMO_SEED_KEY)
    [
      [ "AAPL", "195.5", "12", "0.25" ],
      [ "MSFT", "425", "4.5", "0.30" ],
      [ "NVDA", "140", "8", "0.25" ],
      [ "GOOGL", "175", "3", nil ],
      [ "AMZN", "225", nil, "0.20" ]
    ].each do |symbol, price, quantity, weight|
      stock = Stock.find_or_create_by!(symbol: symbol) { |record| record.last_price = price }
      portfolio.positions.create!(stock: stock, quantity: quantity) if quantity
      portfolio.allocations.create!(stock: stock, target_weight: weight) if weight
    end
  end
end
