class CreatePortfolios < ActiveRecord::Migration[8.0]
  def change
    create_table :portfolios do |t|
      t.string :name, null: false

      t.timestamps
    end

    add_check_constraint :portfolios, "name !~ '^[[:space:]]*$'",
      name: "portfolios_name_present"
  end
end
