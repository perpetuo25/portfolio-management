class AddSeedKeyToPortfolios < ActiveRecord::Migration[8.0]
  def change
    # Names are editable and nonunique. The optional key identifies seed-owned
    # records without using a mutable user-facing value as their identity.
    add_column :portfolios, :seed_key, :string
    add_index :portfolios, :seed_key, unique: true
  end
end
