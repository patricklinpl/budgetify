require "test_helper"

# #459: the name_key SQL function is defined on every connection Rails opens.
class NameKeyFunctionTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  SQL = "SELECT name_key(' ÉPICERIE ')"

  test "it calls NameCheck.key and keeps NULL" do
    connection = ApplicationRecord.lease_connection
    assert_equal "épicerie", connection.select_value(SQL)
    assert_equal NameCheck.key("Straße"), connection.select_value("SELECT name_key('STRASSE')")
    assert_nil connection.select_value("SELECT name_key(NULL)")
  end

  test "a reconnected connection has it" do
    connection = ApplicationRecord.connection_pool.checkout
    connection.reconnect!
    assert_equal "épicerie", connection.select_value(SQL)
    connection.disconnect!
    connection.verify!
    assert_equal "épicerie", connection.select_value(SQL)
    connection.reset!
    assert_equal "épicerie", connection.select_value(SQL)
  ensure
    ApplicationRecord.connection_pool.checkin(connection) if connection
  end

  test "a second thread's connection has it" do
    pool = ApplicationRecord.connection_pool
    pool.with_connection do |mine|
      theirs, value = Thread.new { pool.with_connection { |c| [ c, c.select_value(SQL) ] } }.value
      assert_not_same mine, theirs
      assert_equal "épicerie", value
    end
  end
end
