# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.0].define(version: 2026_12_16_000006) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "allocations", force: :cascade do |t|
    t.bigint "portfolio_id", null: false
    t.bigint "stock_id", null: false
    t.decimal "target_weight", precision: 13, scale: 12, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["portfolio_id", "stock_id"], name: "index_allocations_on_portfolio_id_and_stock_id", unique: true
    t.index ["stock_id"], name: "index_allocations_on_stock_id"
    t.check_constraint "target_weight >= 0::numeric AND target_weight <= 1::numeric", name: "allocations_target_weight_in_range"
  end

  create_table "portfolios", force: :cascade do |t|
    t.string "name", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "seed_key"
    t.index ["seed_key"], name: "index_portfolios_on_seed_key", unique: true
    t.check_constraint "name::text !~ '^[[:space:]]*$'::text", name: "portfolios_name_present"
  end

  create_table "positions", force: :cascade do |t|
    t.bigint "portfolio_id", null: false
    t.bigint "stock_id", null: false
    t.decimal "quantity", precision: 24, scale: 12, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["portfolio_id", "stock_id"], name: "index_positions_on_portfolio_id_and_stock_id", unique: true
    t.index ["stock_id"], name: "index_positions_on_stock_id"
    t.check_constraint "quantity >= 0::numeric AND quantity <> 'NaN'::numeric", name: "positions_quantity_nonnegative"
  end

  create_table "stocks", force: :cascade do |t|
    t.string "symbol", null: false
    t.decimal "last_price", precision: 24, scale: 12, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["symbol"], name: "index_stocks_on_symbol", unique: true
    t.check_constraint "last_price > 0::numeric AND last_price <> 'NaN'::numeric", name: "stocks_last_price_positive"
    t.check_constraint "symbol::text <> ''::text AND symbol::text = upper(symbol::text) AND symbol::text !~ '^[[:space:]]|[[:space:]]$'::text", name: "stocks_symbol_normalized"
  end

  add_foreign_key "allocations", "portfolios"
  add_foreign_key "allocations", "stocks"
  add_foreign_key "positions", "portfolios"
  add_foreign_key "positions", "stocks"
end
