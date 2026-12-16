class CreateAllocations < ActiveRecord::Migration[8.0]
  def change
    create_table :allocations do |t|
      t.references :portfolio, null: false, foreign_key: true, index: false
      t.references :stock, null: false, foreign_key: true
      t.decimal :target_weight, precision: 13, scale: 12, null: false

      t.timestamps
    end

    add_index :allocations, [ :portfolio_id, :stock_id ], unique: true
    add_check_constraint :allocations, "target_weight >= 0 AND target_weight <= 1",
      name: "allocations_target_weight_in_range"
  end
end
