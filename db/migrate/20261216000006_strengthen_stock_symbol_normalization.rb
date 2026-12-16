class StrengthenStockSymbolNormalization < ActiveRecord::Migration[8.0]
  def change
    remove_check_constraint :stocks,
      "symbol = upper(btrim(symbol)) AND symbol !~ '^[[:space:]]*$'",
      name: "stocks_symbol_normalized"
    # btrim alone does not reject tabs/newlines. Reject all exterior whitespace,
    # while retaining symbols with punctuation such as BRK.B.
    add_check_constraint :stocks,
      "symbol <> '' AND symbol = upper(symbol) AND symbol !~ '^[[:space:]]|[[:space:]]$'",
      name: "stocks_symbol_normalized"
  end
end
