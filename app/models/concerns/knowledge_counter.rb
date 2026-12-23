# Increments a record's server_knowledge and reads the new value in the same
# statement (#451). The value in memory can be behind: another request may have
# written since the record was loaded, and a stamp taken from it could be lower
# than one a delta client already holds.
module KnowledgeCounter
  private
    # Also writes `columns` in that statement. The new value and the columns are
    # set on the record without marking them as changed.
    def increment_server_knowledge!(by: 1, **columns)
      raise ActiveRecord::ActiveRecordError, "cannot update a new record" if new_record?
      raise ActiveRecord::ActiveRecordError, "cannot update a destroyed record" if destroyed?

      raise ArgumentError, "knowledge increment must be positive" unless by.is_a?(Integer) && by.positive?

      assignments = [ "server_knowledge = server_knowledge + ?", *columns.keys.map { |name| "#{name} = ?" } ]
      sql = self.class.sanitize_sql_array([
        "UPDATE #{self.class.quoted_table_name} SET #{assignments.join(", ")} WHERE id = ? RETURNING server_knowledge",
        by, *columns.values, id
      ])
      value = self.class.with_connection { |connection| connection.exec_query(sql, "#{self.class.name} Increment Knowledge").rows.dig(0, 0) }
      raise ActiveRecord::RecordNotFound.new("Couldn't find #{self.class.name} with id=#{id}", self.class.name, "id", id) if value.nil?

      columns = columns.merge(server_knowledge: value)
      columns.each { |name, column_value| self[name] = column_value }
      clear_attribute_changes(columns.keys)
      value
    end
end
