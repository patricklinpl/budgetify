# Browser only. Keep the original ledger IDs, not copies of transactions.
# The tombstone retains the source's target, identity and position.
class CategoryRemovalHistory
  STALE = "Nothing was changed: the category or related records have changed.".freeze
  LEDGER = [ Transaction, SubTransaction, ScheduledTransaction, ScheduledSubTransaction ].freeze
  MONTH = %w[category_id month budgeted activity credit_activity snoozed].freeze

  class TooLarge < StandardError; end

  def self.capture(budget, source, destination, history)
    remaining = UndoHistory::MAX_STEP_BYTES
    ids = LEDGER.to_h do |model|
      rows = destination ? source_rows(model, source.id).limit(remaining / 2 + 1).pluck(:id) : []
      remaining -= JSON.generate(rows).bytesize
      raise TooLarge if remaining.negative?
      [ model.table_name, rows ]
    end
    journal = new(budget, source.id, destination&.id, ids)
    journal.capture!
    journal
  rescue TooLarge
    history.clear_all!
    nil
  end

  def self.source_rows(model, id)
    scope = model.where(category_id: id)
    model == ScheduledSubTransaction ? scope : scope.not_deleted
  end

  def initialize(budget, source, destination, ledger)
    @budget, @source, @destination, @ledger = budget, source, destination, ledger
    @ids = [ source, destination ].compact
  end

  def capture!
    @before = { "args" => [ @source, @destination, @ledger ], "months" => months,
      "loans" => loans.pluck(:id), "views" => views.pluck(:id, :public_id, :name),
      "links" => links.pluck(:id, :saved_view_id, :category_id) }
    raise TooLarge if JSON.generate(@before).bytesize > UndoHistory::MAX_STEP_BYTES

    @before["guard"] = fingerprint(@before)
  end

  def record!(history)
    history.record!(kind: :delete_category, before: @before, after: { "guard" => fingerprint(@before) })
  end

  def self.replay!(budget, user, step, undone:)
    budget.with_lock do
      ActiveRecord::Base.uncached do
        raise UndoHistory::Refused, STALE if step.reload.undone == undone
        before = step.before
        journal = new(budget, *before.fetch("args"))
        from, to = undone ? [ step.after, before ] : [ before, step.after ]
        raise UndoHistory::Refused, STALE unless journal.fingerprint(before) == from["guard"]
        journal.apply!(user, before, undone)
        raise UndoHistory::Refused, STALE unless journal.fingerprint(before) == to["guard"]
        step.update!(undone: undone)
      end
    end
  rescue ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid, CategoryRemoval::Blocked
    raise UndoHistory::Refused, STALE
  end

  # Compare semantic values. Earlier undo/redo steps advance delta stamps
  # and may recreate month rows with different database IDs.
  def fingerprint(before)
    cats = @budget.categories.where(id: @ids)
    groups = @budget.category_groups.where(id: cats.select(:category_group_id))
    view_ids = before["views"].map(&:first)
    state = [ values(cats), values(groups), months,
      @budget.categories.not_deleted.where(category_group_id: groups.select(:id)).order(:id).pluck(:id, :position, :name),
      @budget.accounts.where(paired_category_id: @ids).or(@budget.accounts.where(id: before["loans"])).order(:id).pluck(:id, :paired_category_id, :deleted, :closed),
      values(@budget.saved_views.where(id: view_ids)), values(SavedViewCategory.where(saved_view_id: view_ids).or(links)) ]
    LEDGER.each do |model|
      rows = self.class.source_rows(model, @source).or(model.where(id: @ledger.fetch(model.table_name)))
      state << ledger_digest(rows)
      state << ledger_digest(Transaction.where(id: rows.select(:transaction_id))) if model == SubTransaction
      state << ledger_digest(ScheduledTransaction.where(id: rows.select(:scheduled_transaction_id))) if model == ScheduledSubTransaction
    end
    Digest::SHA256.hexdigest(JSON.generate(state))
  end

  def apply!(user, before, undone)
    source = @budget.categories.find(@source)
    destination = @budget.categories.find(@destination) if @destination
    removal = CategoryRemoval.new(nil, source, destination, true, user)
    return removal.call unless undone

    source.update!(deleted: false)
    restore_views!(before)
    @budget.accounts.where(id: before["loans"]).update_all(paired_category_id: @source)
    rows = before["months"].map { |row| MONTH.zip(row).to_h }
    originals, previous = rows.partition { |row| row["category_id"] == @source }
    if destination
      added = originals.pluck("month") - previous.pluck("month")
      MonthCategory.where(category_id: @destination, month: added).delete_all
    end
    MonthCategory.upsert_all(rows, unique_by: %i[category_id month]) if rows.any?
    moves = originals.filter_map do |row|
      amount = row["budgeted"]
      next if amount.zero?

      [ Date.iso8601(row["month"]), amount.positive? ? @destination : @source, amount.positive? ? @source : @destination, amount.abs ]
    end
    removal.reverse_migration!(@budget, @ledger, moves)
    @budget.categories.not_deleted.where.not(payment_account_id: nil).find_each { |c| c.update_column(:knowledge, @budget.next_knowledge!) }
  end

  private
    # The history cap bounds the ID list, not memo sizes. Never materialize
    # a large ledger in memory or instantiate one model per transaction.
    def ledger_digest(scope)
      digest = Digest::SHA256.new
      loop do
        batch = values(scope.limit(500))
        digest.update(JSON.generate(batch))
        break if batch.size < 500

        scope = scope.where(scope.klass.arel_table[:id].gt(batch.last.first))
      end
      digest.hexdigest
    end

    def values(scope)
      scope.order(:id).pluck(*(scope.klass.column_names - %w[created_at updated_at knowledge]))
    end

    def months
      MonthCategory.where(category_id: @ids).order(:category_id, :month).pluck(*MONTH)
    end

    def loans = @budget.accounts.where(paired_category_id: @source)
    def links = SavedViewCategory.where(category_id: @source)
    def views = @budget.saved_views.where(id: links.select(:saved_view_id))

    def restore_views!(before)
      existing = @budget.saved_views.where(id: before["views"].map(&:first)).ids.to_set
      before["views"].each do |id, public_id, name|
        next if existing.include?(id)

        @budget.saved_views.create!(id: id, public_id: public_id, name: name)
      end
      SavedViewCategory.where(id: before["links"].map(&:first)).delete_all
      rows = before["links"].map { |id, view, category| { id: id, saved_view_id: view, category_id: category } }
      SavedViewCategory.insert_all!(rows) if rows.any?
    end
end
