class CreatePositions < ActiveRecord::Migration[8.0]
  def change
    create_table :positions do |t|
      t.references :portfolio, null: false, foreign_key: true, index: false
      t.references :stock, null: false, foreign_key: true
      t.decimal :quantity, precision: 24, scale: 12, null: false

      t.timestamps
    end

    # The unique index also serves lookups by portfolio_id.
    add_index :positions, [ :portfolio_id, :stock_id ], unique: true
    add_check_constraint :positions, "quantity >= 0 AND quantity <> 'NaN'::numeric",
      name: "positions_quantity_nonnegative"
  end
end
