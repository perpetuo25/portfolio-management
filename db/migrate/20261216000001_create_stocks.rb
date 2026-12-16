class CreateStocks < ActiveRecord::Migration[8.0]
  def change
    create_table :stocks do |t|
      t.string :symbol, null: false
      t.decimal :last_price, precision: 24, scale: 12, null: false

      t.timestamps
    end

    add_index :stocks, :symbol, unique: true
    add_check_constraint :stocks,
      "symbol = upper(btrim(symbol)) AND symbol !~ '^[[:space:]]*$'",
      name: "stocks_symbol_normalized"
    add_check_constraint :stocks, "last_price > 0 AND last_price <> 'NaN'::numeric",
      name: "stocks_last_price_positive"
  end
end
