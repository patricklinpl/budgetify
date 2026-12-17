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
  def self.impact(categories)
    ids = categories.map(&:id)
    month = Date.current.beginning_of_month
    funding = CreditCardFunding.new(categories.first.budget) if categories.any?
    rows = MonthCategory.where(category_id: ids)
    {
      categories: categories.size,
      hidden_categories: categories.count(&:hidden),
      transactions: Transaction.not_deleted.where(category_id: ids).count,
      split_lines: SubTransaction.not_deleted.where(category_id: ids).count,
      scheduled_transactions: ScheduledTransaction.not_deleted.where(category_id: ids).count +
        ScheduledSubTransaction.not_deleted.where(category_id: ids).count,
      money_movements: MoneyMovement.not_deleted.where("from_category_id IN (:ids) OR to_category_id IN (:ids)", ids: ids).count,
      targets: categories.count { |category| category.goal_type.present? || !category.goal_target.nil? },
      assigned: rows.sum(:budgeted),
      assigned_months: rows.where.not(budgeted: 0).count,
      activity: rows.sum(:activity),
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
    budget.categories.not_deleted
      .where(internal: false, hidden: false, payment_account_id: nil).where.not(id: excluding_ids)
      .joins(:category_group).where(category_groups: { hidden: false, deleted: false, internal: false })
      .order("category_groups.name, categories.name").includes(:category_group)
  end

  # What the form showed: the category ids, the counts and the assigned
  # amounts by month. Compared again inside the write transaction.
  def self.digest(categories)
    ids = categories.map(&:id).sort
    impact = impact(categories)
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
  def self.delete_category!(category, replacement: nil, return_assigned: false, user: nil, digest: nil)
    new(nil, category, replacement, return_assigned, user).call(digest: digest)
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

  def call(digest: nil)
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

        return_money!(budget) if !@replacement && self.class.assigned?(impact)
        migrate!(budget) if @replacement
        remove!(budget)
        result = impact.merge(migrated_to: @replacement&.public_id, removed_views: @removed_views)
      end
    end
    result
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
    def return_money!(budget)
      MonthCategory.where(category_id: @categories.map(&:id)).where.not(budgeted: 0).order(:category_id, :month).each do |row|
        MonthAssignment.record_movement(budget, row.category, row.month, -row.budgeted, @user)
      end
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
    def record_move_to_replacement!(budget, row)
      return if row.budgeted.zero?

      group = budget.money_movement_groups.create!(group_created_at: Time.current, month: row.month, performed_by_user: @user)
      budget.money_movements.create!(
        money_movement_group: group, month: row.month, moved_at: Time.current, performed_by_user: @user, amount: row.budgeted.abs,
        from_category: row.budgeted.positive? ? row.category : @replacement, to_category: row.budgeted.positive? ? @replacement : row.category
      )
    end

    # Money movements already stored are not rewritten (rule 4). Stored month rows add up per
    # month, which keeps activity, credit activity, card funding and account
    # balances equal to a fresh calculation [engineering]. The replacement's
    # own target, snooze and settings stay as they are.
    def migrate!(budget)
      ids = @categories.map(&:id)
      Transaction.not_deleted.where(category_id: ids).find_each { |t| t.update!(category_id: @replacement.id) }
      SubTransaction.not_deleted.where(category_id: ids).find_each { |s| s.update!(category_id: @replacement.id) }
      ScheduledTransaction.not_deleted.where(category_id: ids).find_each { |s| s.update!(category_id: @replacement.id) }
      lines = ScheduledSubTransaction.where(category_id: ids).includes(:scheduled_transaction).to_a
      lines.each { |s| s.update!(category_id: @replacement.id) }
      # A moved line stamps its schedule, so a delta request returns it.
      lines.map(&:scheduled_transaction).uniq.each(&:save!)
      MonthCategory.where(category_id: ids).find_each do |row|
        target = MonthCategory.find_or_initialize_by(category_id: @replacement.id, month: row.month)
        target.budgeted = target.budgeted.to_i + row.budgeted
        target.activity = target.activity.to_i + row.activity
        target.credit_activity = target.credit_activity.to_i + row.credit_activity
        target.save!
        record_move_to_replacement!(budget, row)
      end
    end
end
