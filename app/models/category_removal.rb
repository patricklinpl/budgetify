# Deleting a category or group (issue #56, #411, CAT-03, CAT-04, CAT-06).
#
# [reference] fixtures/undocumented/categories/delete_category/*.json and
# delete_group/*.json:
# - With no history and no assigned money, the category or group is removed at
#   once, with no confirmation.
# - With an assigned amount but no history, a confirmation says the assigned
#   amounts move to Ready to Assign; Ready to Assign grows by that total.
# - With history, a replacement category is required and everything moves to
#   it; Ready to Assign does not change. Cancelling changes nothing.
# - [reference] issue #56, comment of Nov 23: a deleted category's target is
#   not a reason to refuse. The replacement keeps its own target; the deleted
#   one's target goes away and is never added or copied.
# - [reference] assignments/recent_moves: old moves stay in the list, and a
#   deleted category reads "deleted category".
#
# History means live transactions, live split lines, live schedules or
# schedule lines, or stored activity. Money movements and targets are not
# history [engineering]. Moves are not rewritten to the replacement: they keep
# the deleted category, since rewriting would turn an earlier move between the
# two into a move from a category to itself [reference: YNAB keeps them].
# History moved to a replacement is recorded as one new movement per category
# and month with an assigned amount, from the deleted category to the
# replacement [reference: with_history.json, one movement of 10.00].
class CategoryRemoval
  STALE = "This changed while you were looking at it. Review and try again.".freeze

  class Blocked < StandardError
    attr_reader :impact

    def initialize(message, impact = nil)
      super(message)
      @impact = impact
    end
  end

  # Counts what deleting these categories touches. [engineering] "available"
  # is this month's Available as the plan shows it (CategorySerializer's
  # balance, which carries forward only while positive and restarts after an
  # overspent month), summed over the categories; "available_month" names the
  # month, read on fresh copies (the serializer may build unsaved month rows on
  # a loaded category). The API's impact report carries the same value.
  #
  # [engineering] #593: assigned and activity are summed in Ruby, exactly. SQLite's
  # SUM overflows its integer with "integer overflow" (a 500). A total outside
  # the signed 64-bit range raises Blocked with AmountRange::CATEGORY_MONTH,
  # since no stored amount or API field holds it. check: false returns the
  # exact totals anyway, for the dialogs to show beside the message.
  def self.impact(categories, check: true)
    ids = categories.map(&:id)
    month = Date.current.beginning_of_month
    funding = CreditCardFunding.new(categories.first.budget) if categories.any?
    rows = MonthCategory.where(category_id: ids)
    assigned, activity = rows.pluck(:budgeted, :activity).transpose.map(&:sum)
    assigned ||= 0
    activity ||= 0
    if check && !(AmountRange::RANGE.cover?(assigned) && AmountRange::RANGE.cover?(activity))
      raise Blocked, AmountRange::CATEGORY_MONTH
    end
    {
      categories: categories.size,
      hidden_categories: categories.count(&:hidden),
      transactions: Transaction.not_deleted.where(category_id: ids).count,
      split_lines: SubTransaction.not_deleted.where(category_id: ids).count,
      scheduled_transactions: ScheduledTransaction.not_deleted.where(category_id: ids).count +
        ScheduledSubTransaction.not_deleted.where(category_id: ids).count,
      money_movements: MoneyMovement.not_deleted.where("from_category_id IN (:ids) OR to_category_id IN (:ids)", ids: ids).count,
      targets: categories.count { |category| category.goal_type.present? || !category.goal_target.nil? },
      assigned: assigned,
      assigned_months: rows.where.not(budgeted: 0).count,
      activity: activity,
      activity_months: rows.where("activity <> 0 OR credit_activity <> 0").count,
      available: Category.where(id: ids).includes(:category_group).sum { |category| CategorySerializer.as_json(category, month: month, funding: funding)[:balance] },
      available_month: month
    }
  end

  # Live transactions, split lines, schedules or stored activity. Two months
  # of activity that cancel out still count [engineering].
  def self.history?(impact)
    impact[:transactions].positive? || impact[:split_lines].positive? ||
      impact[:scheduled_transactions].positive? || impact[:activity_months].positive?
  end

  # An assigned amount other than zero in any month needs a confirmation,
  # even when two months cancel out.
  def self.assigned?(impact)
    impact[:assigned_months].positive?
  end

  # Which of the three screens applies: :replace (history), :confirm (assigned
  # money only) or :now (nothing to lose).
  def self.state(impact)
    if history?(impact) then :replace
    elsif assigned?(impact) then :confirm
    else :now
    end
  end

  # The categories a replacement can be chosen from [reference: the picker
  # lists visible categories]; hidden ones are refused when submitted.
  def self.replacements(budget, excluding_ids)
    PlanOrder.categories(
      budget.categories.not_deleted
        .where(internal: false, hidden: false, payment_account_id: nil).where.not(id: excluding_ids)
        .where(category_groups: { hidden: false, deleted: false, internal: false })
    ).includes(:category_group)
  end

  # What the form showed: the category ids, the counts and the assigned
  # amounts by month. Compared again inside the write transaction.
  def self.digest(categories)
    ids = categories.map(&:id).sort
    impact = impact(categories, check: false)
    assigned = MonthCategory.where(category_id: ids).where.not(budgeted: 0).order(:category_id, :month).pluck(:category_id, :month, :budgeted)
    counts = impact.values_at(:categories, :transactions, :split_lines, :scheduled_transactions, :activity_months)
    Digest::SHA256.hexdigest([ ids, counts, assigned.map { |id, month, amount| [ id, month.to_s, amount ] } ].to_json)
  end

  # The notice for saved views removed because they became empty.
  def self.views_notice(names)
    quoted = names.map { |name| "\"#{name}\"" }.to_sentence
    "#{'Saved view'.pluralize(names.size)} #{quoted} #{names.size == 1 ? 'was' : 'were'} removed because #{names.size == 1 ? 'it' : 'they'} became empty."
  end

  # digest: nil skips the check (the API has no digest); a string must match.
  def self.delete_category!(category, replacement: nil, return_assigned: false, user: nil, digest: nil, history: nil)
    new(nil, category, replacement, return_assigned, user).call(digest: digest, history: history)
  end

  def self.delete_group!(group, replacement: nil, return_assigned: false, user: nil, digest: nil)
    new(group, nil, replacement, return_assigned, user).call(digest: digest)
  end

  def initialize(group, category, replacement, return_assigned, user)
    @group = group
    @category = category
    @replacement = replacement
    @return_assigned = return_assigned
    @user = user
  end

  def call(digest: nil, history: nil)
    result = nil
    @removed_views = []
    Category.transaction do
      # [engineering] Read again inside the write transaction (Rails opens it
      # with BEGIN IMMEDIATE) and past the query cache, as MonthAssignment.set!
      # does, so a request that changed these rows meanwhile is seen.
      ActiveRecord::Base.uncached do
        @categories = current_categories
        budget = (@group || @category).budget
        impact = self.class.impact(@categories)
        guard!(impact, digest)

        change = CategoryRemovalHistory.capture(budget, @category, @replacement, history) if history
        return_money!(budget) if !@replacement && self.class.assigned?(impact)
        migrate!(budget) if @replacement
        remove!(budget)
        change&.record!(history)
        result = impact.merge(migrated_to: @replacement&.public_id, removed_views: @removed_views)
      end
    end
    result
  rescue TransactionWriter::OutOfRange => error
    raise Blocked, error.message
  end

  # Undo reuses the forward bulk writer with the endpoints reversed. Never
  # take unrelated rows that already belonged to the replacement.
  def reverse_migration!(budget, rows, moves)
    if @replacement
      scopes = ledger_scopes(@replacement.id).map { |scope| scope.where(id: rows.fetch(scope.table_name)) }
      move_ledger!(budget, scopes, @category.id)
      @replacement.update_column(:knowledge, budget.next_knowledge!)
    end
    record_movements!(budget, moves)
  end

  private
    def current_categories
      if @group
        @group.reload
        raise Blocked, STALE if @group.deleted?
        @group.categories.not_deleted.to_a
      else
        @category.reload
        raise Blocked, STALE if @category.deleted?
        [ @category ]
      end
    end

    # One reverse movement per category and month; deleting the month rows
    # then returns each amount to Ready to Assign exactly once.
    # A positive amount moves from the category to Ready to Assign (nil), a
    # negative one back, as MonthAssignment.record_movement records them.
    def return_money!(budget)
      rows = MonthCategory.where(category_id: @categories.map(&:id)).where.not(budgeted: 0).order(:category_id, :month).pluck(:category_id, :month, :budgeted)
      record_movements!(budget, rows.map { |id, month, budgeted| [ month, budgeted.positive? ? id : nil, budgeted.positive? ? nil : id, budgeted.abs ] })
    end

    def remove!(budget)
      ids = @categories.map(&:id)
      MonthCategory.where(category_id: ids).delete_all
      detach_references!(ids)
      @categories.each { |category| category.update!(deleted: true) }
      @group&.update!(deleted: true)
      budget.categories.not_deleted.where.not(payment_account_id: nil).find_each { |c| c.update_column(:knowledge, budget.next_knowledge!) }
    end

    # Nothing live may point to a deleted category [engineering]: a saved view
    # follows the replacement (or drops the category, and a view left empty
    # goes, since a view needs one), and a loan's pairing follows it or ends.
    def detach_references!(ids)
      links = SavedViewCategory.where(category_id: ids)
      view_ids = links.distinct.pluck(:saved_view_id)
      if @replacement
        links.find_each do |link|
          if SavedViewCategory.exists?(saved_view_id: link.saved_view_id, category_id: @replacement.id)
            link.destroy!
          else
            link.update!(category_id: @replacement.id)
          end
        end
      else
        links.delete_all
      end
      @removed_views = []
      SavedView.where(id: view_ids).includes(:saved_view_categories).each do |view|
        next unless view.saved_view_categories.empty?

        @removed_views << view.name
        view.destroy!
      end
      # [engineering] Two loans must not share one category. The pairing moves
      # to the replacement only when one live loan is paired with the deleted
      # categories and none with the replacement; otherwise the pairings end.
      # A deleted loan keeps no pairing and does not count.
      loans = Account.where(paired_category_id: ids)
      moving = loans.not_deleted.limit(2).pluck(:id)
      free = @replacement && !Account.not_deleted.where(paired_category_id: @replacement.id).exists?
      loans.update_all(paired_category_id: nil)
      Account.where(id: moving).update_all(paired_category_id: @replacement.id) if free && moving.one?
    end

    def guard!(impact, digest)
      if @categories.any? { |c| c.internal? || c.payment? }
        raise Blocked.new("Internal and Credit Card Payment categories cannot be deleted.", impact)
      end
      raise Blocked.new("Internal category groups cannot be deleted.", impact) if @group&.internal?

      if @replacement
        @replacement.reload
        raise Blocked.new("The replacement must be a visible, active category in a visible group, outside the deleted ones. Moving money into hidden or deleted places is not supported.", impact) if invalid_replacement?
      end
      raise Blocked.new(STALE, impact) if digest && digest != self.class.digest(@categories)

      return if @replacement

      if self.class.history?(impact)
        raise Blocked.new("These categories have transactions, scheduled items or activity. Choose a replacement category to move them to.", impact)
      elsif self.class.assigned?(impact) && !@return_assigned
        raise Blocked.new("These categories have money assigned. Confirm to return it to Ready to Assign, or choose a replacement category.", impact)
      end
    end

    def invalid_replacement?
      @replacement.deleted? || @replacement.internal? || @replacement.payment? ||
        @replacement.hidden? || @replacement.category_group.deleted? || @replacement.category_group.hidden? ||
        @replacement.budget_id != (@group || @category).budget_id ||
        @categories.map(&:id).include?(@replacement.id)
    end

    # [reference] both with_history.json recordings hold one money movement
    # from the deleted category to the replacement with the assigned amount
    # (10.00). [inferred] for several months and negative amounts: one movement
    # per category and month with an assigned amount other than zero; a
    # negative amount goes the other way (from the replacement to the deleted
    # category). Earlier movements stay as they are.
    #
    # Money movements already stored are not rewritten (rule 4). Stored month rows add up per
    # month, which keeps activity, credit activity, card funding and account
    # balances equal to a fresh calculation [engineering]. The replacement's
    # own target, snooze and settings stay as they are.
    #
    # [engineering] #484: the month rows merge in one upsert per batch and the
    # movements go in with bulk inserts, instead of one save (with its
    # knowledge stamps) per category and month. The replacement gets one
    # stamp. The card payment categories get one each in remove!. Those were
    # also the last stamps the per-row saves left. Movements keep their
    # per-row order.
    def migrate!(budget)
      ids = @categories.map(&:id)
      migrate_ledger_rows!(budget, ids)
      rows = MonthCategory.where(category_id: ids).order(:id).pluck(:category_id, :month, :budgeted, :activity, :credit_activity)
      return if rows.empty?

      merge_month_rows!(rows)
      moves = rows.reject { |_, _, budgeted| budgeted.zero? }.map do |id, month, budgeted|
        [ month, budgeted.positive? ? id : @replacement.id, budgeted.positive? ? @replacement.id : id, budgeted.abs ]
      end
      record_movements!(budget, moves)
      @replacement.update_column(:knowledge, budget.next_knowledge!)
    end

    # Adds the deleted categories' month rows to the replacement's in Ruby and
    # checks every total before writing final values in one upsert per batch.
    # Adding in SQLite skipped AmountRange.check!: an overflowing integer sum
    # became a REAL and committed, so the totals are computed and checked here
    # inside the deletion's transaction instead. A replacement row is created
    # for every month that had a row, as find_or_initialize_by and save! did;
    # an existing row whose source rows are all zero keeps its updated_at, as a
    # save without changes did.
    def merge_month_rows!(rows)
      touched = {}
      sums = rows.each_with_object({}) do |(_, month, budgeted, activity, credit), totals|
        total = totals[month] ||= [ 0, 0, 0 ]
        total[0] += budgeted
        total[1] += activity
        total[2] += credit
        touched[month] ||= !budgeted.zero? || !activity.zero? || !credit.zero?
      end
      existing_months = {}
      MonthCategory.where(category_id: @replacement.id, month: sums.keys).pluck(:month, :budgeted, :activity, :credit_activity, :updated_at).each do |month, budgeted, activity, credit, updated_at|
        total = sums[month]
        next unless total

        existing_months[month] = updated_at
        total[0] += budgeted
        total[1] += activity
        total[2] += credit
      end
      sums.each_value { |budgeted, activity, credit| AmountRange.check!(budgeted, activity, credit, message: AmountRange::CATEGORY_MONTH) }
      now = Time.current
      merge = Arel.sql(<<~SQL.squish)
        budgeted = excluded.budgeted,
        activity = excluded.activity,
        credit_activity = excluded.credit_activity,
        updated_at = excluded.updated_at
      SQL
      sums.each_slice(500) do |slice|
        values = slice.map do |month, (budgeted, activity, credit)|
          existing_updated_at = existing_months[month]
          { category_id: @replacement.id, month: month, budgeted: budgeted, activity: activity, credit_activity: credit,
            created_at: now, updated_at: (existing_updated_at && !touched[month]) ? existing_updated_at : now }
        end
        MonthCategory.upsert_all(values, unique_by: %i[category_id month], on_duplicate: merge, record_timestamps: false)
      end
    end

    # Each move is [month, from_category_id, to_category_id, amount], where nil
    # is Ready to Assign. Each gets one group and one movement. They are
    # stamped group, then movement, in the given order, as the per-row creates
    # were. The reservation shares the deletion's write transaction.
    def record_movements!(budget, moves)
      return if moves.empty?

      budget.reserve_knowledge!(moves.size * 2) do |range|
        now = Time.current
        user_id = @user&.id
        groups = moves.each_with_index.map do |(month, *), index|
          { budget_id: budget.id, public_id: SecureRandom.uuid, group_created_at: now, month: month, performed_by_user_id: user_id,
            knowledge: range.begin + index * 2, deleted: false, created_at: now, updated_at: now }
        end
        group_ids = groups.each_slice(500).flat_map { |slice| insert_exactly!(MoneyMovementGroup, slice).rows }.to_h
        movements = moves.each_with_index.map do |(month, from_id, to_id, amount), index|
          { budget_id: budget.id, public_id: SecureRandom.uuid, money_movement_group_id: group_ids.fetch(groups[index][:public_id]), month: month,
            moved_at: now, performed_by_user_id: user_id, from_category_id: from_id, to_category_id: to_id, amount: amount,
            knowledge: range.begin + index * 2 + 1, deleted: false, created_at: now, updated_at: now }
        end
        movements.each_slice(500) { |slice| insert_exactly!(MoneyMovement, slice) }
      end
    end

    # SQLite does not promise RETURNING order, so rows come back as
    # [public_id, id] pairs.
    def insert_exactly!(model, rows)
      result = model.insert_all!(rows, returning: %i[public_id id], record_timestamps: false)
      raise ActiveRecord::StaleObjectError.new(@group || @category, "migrate") unless result.length == rows.size

      result
    end

    # Reserve once for the rows the old save callbacks stamped. Keep the
    # same order: ordinary rows by ID, then one stamp per affected schedule
    # in the order the old indexed scan reached its first affected line.
    def migrate_ledger_rows!(budget, ids)
      move_ledger!(budget, ledger_scopes(ids), @replacement.id)
    end

    def ledger_scopes(ids)
      [
        Transaction.not_deleted.where(category_id: ids),
        SubTransaction.not_deleted.where(category_id: ids),
        ScheduledTransaction.not_deleted.where(category_id: ids),
        ScheduledSubTransaction.where(category_id: ids)
      ]
    end

    def move_ledger!(budget, scopes, destination_id)
      lines = scopes.pop
      parents = ScheduledTransaction.where(id: lines.select(:scheduled_transaction_id))
      counts = scopes.map(&:count)
      parent_count = parents.count
      count = counts.sum + parent_count
      return if count.zero?

      budget.reserve_knowledge!(count) do |range|
        prior = range.begin - 1
        now = Time.current
        scopes.zip(counts).each do |scope, size|
          next if size.zero?

          selection = "SELECT id, ROW_NUMBER() OVER (ORDER BY id) AS position FROM (#{scope.select(:id).to_sql})"
          stamp_rows!(scope.klass, selection, prior, size, category_id: destination_id, updated_at: now)
          prior += size
        end
        if parent_count.positive?
          # A line's original category orders the parent, so stamp before moving
          # the lines. Keep the old extra stamp when a parent also changed category.
          stamp_rows!(ScheduledTransaction, numbered_schedule_parents(lines), prior, parent_count, updated_at: now)
        end
        lines.update_all(category_id: destination_id, updated_at: now)
      end
    end

    def numbered_schedule_parents(lines)
      <<~SQL
        SELECT scheduled_transaction_id AS id, ROW_NUMBER() OVER (ORDER BY first_line) AS position
        FROM (
          SELECT scheduled_transaction_id, MIN(line_order) AS first_line
          FROM (
            SELECT scheduled_transaction_id, ROW_NUMBER() OVER (ORDER BY category_id, id) AS line_order
            FROM (#{lines.joins(:scheduled_transaction).select(:scheduled_transaction_id, :category_id, :id).to_sql})
          )
          GROUP BY scheduled_transaction_id
        )
      SQL
    end

    # SQLite ROW_NUMBER assigns each affected ID a distinct delta stamp. The
    # scope, count, reservation, updates and deletion share the existing write
    # transaction. Only fixed model table/column names are used in the SQL;
    # Rails quotes the scope and binds the values in the new attributes.
    def stamp_rows!(model, selection, prior, count, **attributes)
      table = model.quoted_table_name
      assignments = [ "knowledge = ? + numbered.position", *attributes.keys.map { |column| "#{column} = ?" } ]
      sql = model.sanitize_sql_array([ <<~SQL, prior, *attributes.values ])
        WITH numbered AS MATERIALIZED (
          #{selection}
        )
        UPDATE #{table}
        SET #{assignments.join(", ")}
        FROM numbered WHERE #{table}.id = numbered.id
      SQL
      changed = model.with_connection { |connection| connection.update(sql, "Bulk #{model.name} Category Migration") }
      raise ActiveRecord::StaleObjectError.new(@group || @category, "migrate") unless changed == count
    end
end
