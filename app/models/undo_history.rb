# Server-side Undo and Redo for one user, plan, session and page-load token
# (Undo slice 1, engineering decisions in the spec of record, revision 3).
#
# The stack lives in undo_steps, not the cookie session, so a step can hold
# split snapshots. Recording and applying run inside the caller's database
# transaction: data and stack commit or roll back together.
class UndoHistory
  MAX_STEPS = 50
  MAX_STEP_BYTES = 64 * 1024
  STALE = "Nothing was changed: the transaction was edited or reconciled after that step, so it cannot be applied safely.".freeze
  TARGET_STALE = "Nothing was changed: the target was edited or the category was deleted after that step, so it cannot be applied safely.".freeze
  ASSIGN_STALE = "Nothing was changed: the assigned amount was changed or the category was deleted after that step, so it cannot be applied safely.".freeze
  CATEGORY_STALE = "Nothing was changed: the category was deleted after that step, so it cannot be applied safely.".freeze
  PAYEE_STALE = "Nothing was changed: the payee was deleted after that step, so it cannot be applied safely.".freeze
  EXPECTED_INCOME_STALE = "Nothing was changed: the expected income was changed after that step, so it cannot be applied safely.".freeze
  CLEARED = "Undo history was cleared because that change cannot be undone.".freeze

  class Refused < StandardError; end

  attr_reader :notice

  def initialize(user:, budget:, session_key:, token:)
    @user = user
    @budget = budget
    @session_key = session_key.to_s
    @token = token.to_s
  end

  def steps = UndoStep.where(user: @user, budget: @budget, session_key: @session_key, token: @token)
  def can_undo? = steps.where(undone: false).exists?
  def can_redo? = steps.where(undone: true).exists?

  # A recorded step drops the redo steps. A step over the size cap is never
  # truncated: it is not recorded and the whole history is cleared, so an older
  # step is never offered as the latest. Returns true when recorded.
  def record!(kind:, before:, after:, max_bytes: MAX_STEP_BYTES)
    before_json = JSON.generate(before)
    after_json = JSON.generate(after)
    bytes = before_json.bytesize + after_json.bytesize
    return clear_all! if bytes > max_bytes

    UndoStep.transaction do
      steps.where(undone: true).delete_all
      position = steps.maximum(:position).to_i + 1
      UndoStep.create!(user: @user, budget: @budget, session_key: @session_key, token: @token, position: position,
        kind: kind.to_s, before_json: before_json, after_json: after_json, byte_size: bytes)
      excess = steps.count - MAX_STEPS
      steps.order(:position).limit(excess).delete_all if excess.positive?
    end
    true
  end

  def clear_all!
    steps.delete_all
    @notice = CLEARED
    false
  end

  def undo!
    step = steps.where(undone: false).order(position: :desc).first
    raise Refused, "There is nothing to undo." if step.nil?

    apply!(step, from: step.after, to: step.before, undone: true)
    "Undid #{label(step)}."
  end

  def redo!
    step = steps.where(undone: true).order(:position).first
    raise Refused, "There is nothing to redo." if step.nil?

    apply!(step, from: step.before, to: step.after, undone: false)
    "Redid #{label(step)}."
  end

  private
    def label(step)
      return "deleting the category" if step.kind == "delete_category"
      return "deleting unused payees" if step.kind == "delete_payees"

      { "create" => "adding the transaction", "edit" => "the transaction edit", "delete" => "deleting the transaction", "create_scheduled" => "adding the scheduled transaction", "split_scheduled" => "the scheduled split", "edit_scheduled" => "the scheduled transaction edit", "delete_scheduled" => "deleting the scheduled transaction", "enter" => "entering the scheduled transaction", "reset" => "resetting the available amount", "underfunded" => "the Underfunded assignment", "reset_available" => "Reset Available Amounts", "reset_assigned" => "Reset Assigned Amounts", "import" => "the file import", "reconcile" => "reconciling the account", "target" => "the target change", "target_snooze" => "the target snooze", "combine_payees" => "combining the payees", "assign" => "the assigned amount", "move" => "the money move", "category_group_move" => "moving the category", "cover" => "covering the overspending", "bulk_memo" => "changing the memos", "bulk_clear" => "clearing the transactions", "bulk_flag" => "changing the flags", "bulk_categorize" => "categorizing the transactions", "bulk_duplicate" => "duplicating the transactions", "bulk_delete" => "deleting the transactions", "expected_income" => "the expected income", "bulk_approve" => "approving the transactions", "bulk_reject" => "rejecting the transactions", "match" => "matching the transactions", "unmatch" => "unmatching the transactions", "payee_rule" => "the renaming rule change" }.fetch(step.kind)
    end

    def apply!(step, from:, to:, undone:)
      return CategoryRemovalHistory.replay!(@budget, @user, step, undone: undone) if step.kind == "delete_category"
      return UnusedPayeeCleanup.replay!(@budget, step, undone: undone) if step.kind == "delete_payees"
      return apply_combine!(step, undone) if step.kind == "combine_payees"
      return apply_payee_rule!(step, from: from, to: to, undone: undone) if step.kind == "payee_rule"
      return apply_expected_income!(step, from: from, to: to, undone: undone) if step.kind == "expected_income"
      return apply_category_group_move!(step, from: from, to: to, undone: undone) if step.kind == "category_group_move"

      writer = TransactionWriter.new(@budget)
      Transaction.transaction do
        tx_ids = from["tx"].keys.map(&:to_i)
        sub_ids = from["sub"].keys.map(&:to_i)
        live = @budget.transactions.where(id: tx_ids).lock.index_by(&:id)
        live_subs = SubTransaction.where(id: sub_ids).lock.index_by(&:id)
        live_sched = @budget.scheduled_transactions.where(id: (from["sched"] || {}).keys.map(&:to_i)).lock.index_by(&:id)
        check_current!(from, to, live, live_subs)
        check_scheduled!(from, live_sched)
        check_lines!(from, to, live_sched)
        check_references!(to)
        check_reset!(from)
        check_assign!(from)
        check_target!(from)
        check_snooze!(from)
        check_accounts!(to)
        live_accts = check_reconciled!(from)
        loan_months = check_loan_months!(from, to, live)

        live.values.reject(&:deleted).each { |transaction| writer.effects!(transaction, -1) }
        restore!(to, live, live_subs)
        restore_scheduled!(to, live_sched)
        restore_lines!(to)
        restore_reset!(to)
        restore_assign!(from, to)
        restore_reconciled!(to, live_accts)
        restore_target!(to)
        restore_snooze!(to)
        @budget.transactions.where(id: tx_ids, deleted: false).find_each { |transaction| writer.effects!(transaction, +1) }
        # A step that would leave a loan month without its interest, or with
        # it twice, is refused; raising rolls the whole step back (#436).
        raise Refused, STALE unless loan_months.all? { |month, gap, held| month.no_worse_than?(gap, held) }
        step.update!(undone: undone)
      end
    end

    # A step that touched a loan's payment holds that loan month's held-back
    # rows, and refuses once they changed (#436). Returns [month, gap, held] for the
    # months whose rule must still hold after the step: those with other
    # payments or interest than the step left, and, for a step recorded before
    # the images existed, every month its rows are in. A month that was off
    # its target to begin with is still one of them: it is remembered with its
    # gap (held - target) and its held interest, and the step is refused if it leaves the month
    # unsettled with a larger gap, one of the other sign, or less interest held
    # than before (the target can fall with the payments, so a smaller gap alone
    # does not mean the interest was kept). A rate edit or a
    # payment in an earlier month moves the target without deriving the month
    # again.
    def check_loan_months!(from, to, live_rows)
      section = from[LoanStep::KEY]
      months = if section
        section.filter_map do |key, image|
          month = LoanMonth.parse(key)
          now = month.image
          raise Refused, STALE unless now["rows"] == image["rows"]
          month unless now["basis"] == image["basis"]
        end
      else
        LoanStep.months_of(@budget, from, to, live_rows)
      end
      months.map { |month| [ month, month.gap, month.held ] }
    end

    # Combining payees (#65 PAYEE-03) moves rows between payees and changes no
    # money, so it has its own compact step (PayeeCombine).
    def apply_combine!(step, undone)
      Transaction.transaction do
        PayeeCombine.replay!(@budget, step, undone ? :undo : :redo)
        step.update!(undone: undone)
      end
    end

    # Payee renaming rules (#417): see UndoPayeeRule.
    def apply_payee_rule!(step, from:, to:, undone:)
      Transaction.transaction do
        UndoPayeeRule.replay!(@budget, from, to)
        step.update!(undone: undone)
      end
    end

    def apply_category_group_move!(step, from:, to:, undone:)
      @budget.with_lock do
        PlanCategoryMove.replay!(@budget, from: from, to: to)
        step.update!(undone: undone)
      end
    end

    # Expected Income (#413) belongs to the plan, not to a month, so a step
    # recorded in December still applies in January. It is refused when the
    # value is no longer the one the step left behind.
    def apply_expected_income!(step, from:, to:, undone:)
      Budget.transaction do
        current = Budget.uncached { Budget.where(id: @budget.id).pick(:expected_income) }
        raise Refused, EXPECTED_INCOME_STALE unless current == from["expected_income"]["value"]

        @budget.update_columns(expected_income: to["expected_income"]["value"])
        step.update!(undone: undone)
      end
    end

    # Field-level compare of the live rows against the snapshot the step left
    # behind. Any difference (another path, a second tab, a later reconcile)
    # refuses the whole step and changes nothing.
    def check_current!(from, to, live, live_subs)
      from["tx"].each do |id, attrs|
        row = live[id.to_i]
        if attrs.nil?
          raise Refused, STALE if row && !row.deleted
        else
          raise Refused, STALE if row.nil? || row.attributes.slice(*UndoSnapshot::TX_FIELDS).as_json != attrs
        end
      end
      from["sub"].each do |id, attrs|
        row = live_subs[id.to_i]
        if attrs.nil?
          # A missing child in a legacy snapshot can be a retired row from
          # the opposite replay. It must still match that row's full image.
          expected = to["sub"][id]&.merge("deleted" => true)
          raise Refused, STALE if row && row.attributes.slice(*UndoSnapshot::SUB_FIELDS).as_json != expected
        elsif row.nil? || row.attributes.slice(*UndoSnapshot::SUB_FIELDS).as_json != attrs
          raise Refused, STALE
        end
      end
    end

    # An Enter Now step also holds the schedule's date_next. The same
    # field-level refusal applies when the schedule changed since.
    def check_scheduled!(from, live_sched)
      (from["sched"] || {}).each do |id, attrs|
        row = live_sched[id.to_i]
        raise Refused, STALE if row.nil? || row.attributes.slice(*UndoSnapshot::SCHED_FIELDS).as_json != attrs
      end
    end

    # A step on a schedule holds its live split lines (#407): lines changed,
    # added or removed since refuse it. A step recorded before lines were
    # snapshotted has no key; it still applies unless it would give a schedule
    # that is split now another amount, a category or a transfer account.
    def check_lines!(from, to, live_sched)
      section = from[UndoSnapshot::LINES_KEY]
      if section
        raise Refused, STALE unless UndoSnapshot.lines_image(section.keys.map(&:to_i)) == section
      else
        live_sched.each do |id, row|
          attrs = to["sched"].fetch(id.to_s)
          raise Refused, STALE if row.split? && (attrs["amount"] != row.amount || attrs["category_id"] || attrs["transfer_account_id"])
        end
      end
    end

    # A schedule that is written back live, and its lines, must not point at a
    # category, payee or account deleted (or combined away) since the step: it
    # could not be entered. A step without lines brings back the lines the
    # schedule has now. Checked before anything is written.
    def check_references!(to)
      (to["sched"] || {}).each do |id, attrs|
        next if attrs["deleted"]

        lines = (to[UndoSnapshot::LINES_KEY] || UndoSnapshot.lines_image([ id.to_i ])).fetch(id, {}).values
        raise Refused, STALE unless [ attrs, *lines ].all? { |image| references_live?(image) }
      end
      check_posted_references!(to)
    end

    # A transaction or split line the step brings back live must not point to
    # a category or payee deleted since [engineering]. Check the whole replay
    # before writing anything; removed lines and lines under a removed parent
    # are not live, and hidden payees are still valid.
    def check_posted_references!(to)
      live_tx = to["tx"].reject { |_, attrs| attrs.nil? || attrs["deleted"] }
      parents_deleted = @budget.transactions.where(id: to["sub"].values.compact.map { |a| a["transaction_id"] }.uniq - live_tx.keys.map(&:to_i), deleted: true).pluck(:id)
      live_lines = to["sub"].values.select do |attrs|
        next false if attrs.nil? || attrs["deleted"]

        parent = to["tx"][attrs["transaction_id"].to_s]
        parent ? (!parent["deleted"]) : parents_deleted.exclude?(attrs["transaction_id"])
      end
      images = live_tx.values + live_lines
      categories = images.filter_map { |attrs| attrs["category_id"] }.uniq
      if categories.any? && @budget.categories.not_deleted.where(id: categories).count != categories.size
        raise Refused, CATEGORY_STALE
      end

      payees = images.filter_map { |attrs| attrs["payee_id"] }.uniq
      raise Refused, PAYEE_STALE if payees.any? && @budget.payees.not_deleted.where(id: payees).count != payees.size
    end

    def references_live?(attrs)
      { "category_id" => @budget.categories, "payee_id" => @budget.payees, "account_id" => @budget.accounts, "transfer_account_id" => @budget.accounts }.all? do |key, scope|
        attrs[key].nil? || scope.not_deleted.exists?(id: attrs[key])
      end
    end

    # Lines are soft rows: the ones the step left are marked deleted and the
    # ones it restores are written back.
    def restore_lines!(to)
      (to[UndoSnapshot::LINES_KEY] || {}).each do |id, lines|
        all = ScheduledSubTransaction.where(scheduled_transaction_id: id.to_i)
        all.not_deleted.where.not(id: lines.keys.map(&:to_i)).find_each { |line| line.update!(deleted: true) }
        lines.each do |line_id, attrs|
          line = all.find_by(id: line_id.to_i)
          raise Refused, STALE if line.nil?

          line.update!(attrs.except("public_id"))
        end
      end
    end

    # A Reset Available step guards every figure it relied on (assigned,
    # activity, carry-forward available, eligibility) in the locked category
    # against the image it starts from (after for Undo, before for Redo), and
    # the plan month must still be the current month. Only assigned is written.
    def check_reset!(from)
      section = from["reset"]
      return if section.nil?

      month = Date.iso8601(section["month"])
      raise Refused, STALE unless month == Date.current.beginning_of_month

      @budget.categories.where(id: section["cat"].keys.map(&:to_i)).lock.to_a
      section["cat"].each do |id, figures|
        category = @budget.categories.find_by(id: id.to_i)
        raise Refused, STALE if category.nil? || UndoSnapshot.reset_image(category, month)["cat"][id] != figures
      end
    end

    # Writes assigned back through the assignment ledger (a new movement row,
    # nothing deleted), then checks the result is the image it restores.
    def restore_reset!(to)
      section = to["reset"]
      return if section.nil?

      month = Date.iso8601(section["month"])
      section["cat"].each do |id, figures|
        category = @budget.categories.find(id.to_i)
        MonthAssignment.set!(budget: @budget, category: category, month: month, amount: figures["assigned"], user: @user)
        raise Refused, STALE unless UndoSnapshot.reset_image(category, month)["cat"][id] == figures
      end
    end

    # An assign, move or cover step (#408) guards only Assigned of its
    # categories: each must still hold the amount the step left, and the plan
    # month must still be the current month. Activity and Available are not
    # guarded, so a later transaction does not block Undo. A hidden category
    # is still written back; a missing or deleted one refuses the step.
    def check_assign!(from)
      section = from["assign"]
      return if section.nil?

      # [engineering] The current month or the next: a step on the next month
      # stays valid when that month becomes the current one (#409).
      current = Date.current.beginning_of_month
      raise Refused, ASSIGN_STALE unless [ current, current.next_month ].include?(Date.iso8601(section["month"]))

      ids = section["cat"].keys.map(&:to_i)
      live = @budget.categories.where(id: ids).lock.index_by(&:id)
      MonthCategory.uncached do
        section["cat"].each do |id, figures|
          category = live[id.to_i]
          raise Refused, ASSIGN_STALE if category.nil? || category.deleted
          raise Refused, ASSIGN_STALE unless MonthCategory.find_by(category_id: category.id, month: Date.iso8601(section["month"]))&.budgeted.to_i == figures["assigned"]
        end
      end
    end

    # Adds ledger rows and deletes none. Two categories whose changes cancel
    # out are written back as ONE movement (the one that gains to the one that
    # gives); otherwise each category is set on its own.
    def restore_assign!(from, to)
      section = to["assign"]
      return if section.nil?

      month = Date.iso8601(section["month"])
      MoneyMove.write_transaction do
        changes = section["cat"].filter_map do |id, figures|
          category = @budget.categories.find(id.to_i)
          [ category, figures["assigned"] - from["assign"]["cat"][id]["assigned"] ] unless figures["assigned"] == from["assign"]["cat"][id]["assigned"]
        end
        if changes.size == 2 && changes.sum { |_, delta| delta }.zero?
          (giver, gives), (taker, _) = changes.sort_by { |_, delta| delta }
          MoneyMove.write!(budget: @budget, source: giver, destination: taker, month: month, amount: -gives, user: @user)
        else
          changes.each do |category, _|
            saved = MonthAssignment.set!(budget: @budget, category: category, month: month, amount: to["assign"]["cat"][category.id.to_s]["assigned"], user: @user)
            raise Refused, ASSIGN_STALE if saved.errors.any?
          end
        end
      end
    end

    # A reconcile step holds the account's reconciled stamp (#63 REC-06). A
    # later reconciliation (another tab, another session) moved it, so the
    # step refuses rather than putting an older stamp over a newer one.
    def check_reconciled!(from)
      section = from["acct"] || {}
      live = @budget.accounts.where(id: section.keys.map(&:to_i)).lock.index_by(&:id)
      section.each do |id, attrs|
        account = live[id.to_i]
        raise Refused, STALE if account.nil? || account.reconciled_stamp.presence != attrs["last_reconciled_at"]
      end
      live
    end

    def restore_reconciled!(to, live_accts)
      (to["acct"] || {}).each do |id, attrs|
        stamp = attrs["last_reconciled_at"]
        live_accts.fetch(id.to_i).update!(last_reconciled_at: stamp && Time.iso8601(stamp))
      end
    end

    # A target step (#58 TARGET-03) guards the category's target fields
    # against the image it starts from: a later edit through another tab or
    # the API refuses the step. Only the target fields are written back.
    def check_target!(from)
      section = from["target"]
      return if section.nil?

      ids = section["cat"].keys.map(&:to_i)
      live = @budget.categories.where(id: ids).lock.index_by(&:id)
      section["cat"].each do |id, fields|
        category = live[id.to_i]
        # Only the stored keys are compared: a step saved before a target
        # field was added (goal_created_on, #401) has no key for it.
        raise Refused, TARGET_STALE if category.nil? || category.deleted || UndoSnapshot.target_image(category)["cat"][id].slice(*fields.keys) != fields
      end
    end

    # A snooze step (#58 TARGET-02) guards and restores only the flag.
    def check_snooze!(from)
      section = from["snooze"]
      return if section.nil?

      month = Date.iso8601(section["month"])
      section["cat"].each do |id, fields|
        category = @budget.categories.lock.find_by(id: id.to_i)
        raise Refused, TARGET_STALE if category.nil? || category.deleted
        live = category.month_categories.find_by(month: month)&.snoozed? || false
        raise Refused, TARGET_STALE if live != fields["snoozed"]
      end
    end

    def restore_snooze!(to)
      section = to["snooze"]
      return if section.nil?

      month = Date.iso8601(section["month"])
      section["cat"].each do |id, fields|
        category = @budget.categories.find(id.to_i)
        category.month_categories.find_or_create_by!(month: month).update!(snoozed: fields["snoozed"])
      end
    end

    def restore_target!(to)
      section = to["target"]
      return if section.nil?

      section["cat"].each do |id, fields|
        category = @budget.categories.find(id.to_i)
        category.update!(fields.slice(*UndoSnapshot::TARGET_FIELDS))
        # A step recorded before goal_created_on existed has no key for it, so
        # restoring a category without a target must not leave a date behind.
        category.update!(goal_created_on: nil) if !MonthlyTarget.any?(category) && category.goal_created_on
      end
    end

    def restore_scheduled!(to, live_sched)
      (to["sched"] || {}).each { |id, attrs| live_sched.fetch(id.to_i).update!(attrs) }
    end

    def check_accounts!(to)
      ids = to["tx"].values.compact.reject { |attrs| attrs["deleted"] }.flat_map { |attrs| [ attrs["account_id"], attrs["transfer_account_id"] ] }.compact.uniq
      raise Refused, "That account no longer exists, so nothing was changed." if @budget.accounts.not_deleted.where(id: ids).count != ids.size
    end

    def restore!(to, live, live_subs)
      to["tx"].each do |id, attrs|
        row = live.fetch(id.to_i)
        attrs ? row.update!(attrs.except("public_id")) : row.update!(deleted: true)
      end
      to["sub"].each do |id, attrs|
        row = live_subs[id.to_i]
        if attrs.nil?
          next unless row

          # A legacy split edit may omit the child but keep its parent live.
          # Retire that child for deltas; leave whole-creation Undo unchanged.
          parent = to["tx"][row.transaction_id.to_s]
          parent && !parent["deleted"] ? row.update!(deleted: true) : row.destroy!
        elsif row
          row.update!(attrs.except("public_id"))
        else
          SubTransaction.create!(attrs.merge("id" => id.to_i))
        end
      end
    end
end
