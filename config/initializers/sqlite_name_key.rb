# `name_key(text)` in SQL is NameCheck.key in Ruby (#459). SQLite's LOWER()
# changes only ASCII letters, so it cannot compare names like "Épicerie".
#
# The function lives in the connection, so it is defined in
# configure_connection, which Rails runs for every new, reconnected and reset
# connection. Never use it in an index, a generated column, schema.rb or a
# migration: the sqlite3 command line tool and backups do not know it.
module SqliteNameKey
  FLAGS = SQLite3::Constants::TextRep::UTF8 | SQLite3::Constants::TextRep::DETERMINISTIC

  # A lookup calls the function once per payee of the plan, so each connection
  # remembers the keys it has computed. The key depends only on the text.
  MAX_REMEMBERED = 20_000

  private
    def configure_connection
      super
      keys = {}
      @raw_connection.define_function_with_flags("name_key", FLAGS) do |text|
        next if text.nil?

        keys.clear if keys.size >= MAX_REMEMBERED
        keys[text] ||= NameCheck.key(text).freeze
      end
    end
end

ActiveSupport.on_load(:active_record_sqlite3adapter) { prepend SqliteNameKey }
