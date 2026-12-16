require "test_helper"

class DatabaseConstraintsTest < ActiveSupport::TestCase
  setup do
    @portfolio = Portfolio.create!(name: "Investments")
    @stock = Stock.create!(symbol: "AAPL", last_price: "100")
    @position = @portfolio.positions.create!(stock: @stock, quantity: "1")
    @allocation = @portfolio.allocations.create!(stock: @stock, target_weight: "0.4")
  end

  test "unique indexes reject duplicates when validations are bypassed" do
    [ @stock, @position, @allocation ].each do |record|
      assert_database_rejects(ActiveRecord::RecordNotUnique) do
        record.dup.save!(validate: false)
      end
    end
  end

  test "required columns reject null even without model validations" do
    {
      @stock => [ :symbol, :last_price ],
      @portfolio => [ :name ],
      @position => [ :portfolio_id, :stock_id, :quantity ],
      @allocation => [ :portfolio_id, :stock_id, :target_weight ]
    }.each do |record, columns|
      columns.each do |column|
        assert_database_rejects(ActiveRecord::NotNullViolation) do
          record.class.where(id: record.id).update_all(column => nil)
        end
      end
    end
  end

  test "check constraints reject invalid numeric values and blank identifiers" do
    [
      [ @stock, :last_price, "0" ],
      [ @stock, :last_price, "-1" ],
      [ @stock, :last_price, BigDecimal("NaN") ],
      [ @stock, :symbol, "aapl" ],
      [ @stock, :symbol, " AAPL " ],
      [ @stock, :symbol, "\t" ],
      [ @stock, :symbol, "" ],
      [ @stock, :symbol, "\tAAPL" ],
      [ @stock, :symbol, "AAPL\t" ],
      [ @stock, :symbol, "\nAAPL" ],
      [ @stock, :symbol, "AAPL\n" ],
      [ @stock, :symbol, "\rAAPL" ],
      [ @stock, :symbol, "AAPL\r" ],
      [ @stock, :symbol, "\vAAPL" ],
      [ @stock, :symbol, "AAPL\f" ],
      [ @portfolio, :name, " " ],
      [ @position, :quantity, "-1" ],
      [ @position, :quantity, BigDecimal("NaN") ],
      [ @allocation, :target_weight, "-0.1" ],
      [ @allocation, :target_weight, "1.1" ],
      [ @allocation, :target_weight, BigDecimal("NaN") ]
    ].each do |record, column, value|
      assert_database_rejects(ActiveRecord::StatementInvalid) do
        # update_all still applies normalized attribute types. Raw SQL is needed
        # to verify that PostgreSQL itself rejects unnormalized symbols.
        connection = ApplicationRecord.connection
        connection.execute(
          "UPDATE #{connection.quote_table_name(record.class.table_name)} " \
          "SET #{connection.quote_column_name(column)} = #{connection.quote(value)} " \
          "WHERE id = #{connection.quote(record.id)}"
        )
      end
    end
  end

  test "foreign keys prevent orphaned positions and allocations" do
    [ @position, @allocation ].each do |record|
      [ :portfolio_id, :stock_id ].each do |column|
        assert_database_rejects(ActiveRecord::InvalidForeignKey) do
          record.class.where(id: record.id).update_all(column => 0)
        end
      end
    end
  end

  test "foreign keys prevent deleting referenced parents outside ActiveRecord callbacks" do
    [ @stock, @portfolio ].each do |record|
      assert_database_rejects(ActiveRecord::InvalidForeignKey) do
        record.class.where(id: record.id).delete_all
      end
    end
  end

  private
    # PostgreSQL errors abort the transaction; a savepoint keeps each assertion
    # independent while deliberately bypassing ActiveRecord validations.
    def assert_database_rejects(error, &block)
      assert_raises(error) do
        ApplicationRecord.transaction(requires_new: true, &block)
      end
    end
end
