# Combine payees (#65 PAYEE-03). [reference] Two payees combined into one keep
# every transaction with its original amount, account, date and category; Undo
# separates them again and Redo recombines them, money unchanged.
#
# [engineering] The typed name picks the payee that is kept: a payee of the plan
# with that name (ignoring case, as payee names are unique that way) is kept,
# otherwise the first selected payee by name is kept and renamed to it. The other
# selected payees are marked deleted, the way the API reports a removed payee,
# and every row that pointed at them (transactions, split lines, scheduled
# transactions and their split lines, payee locations; deleted rows too, so
# nothing points at a deleted payee) now points at the kept payee. Only the payee
# changes on those rows, so no balance or category figure moves.
#
# The Undo step stores the ids of the rows it moved, not row images, so a large
# combine still fits the step size cap. Undo and Redo refuse, changing nothing,
# when the payees or the moved rows were changed after the step. The step also
# stores the ids of the other payees that already shared a name with a combined
# one (duplicates from before #459), so they do not block Undo or Redo.
#
# [engineering] #417 The renaming rules of the combined payees move to the kept
# payee. [reference] fixtures/undocumented/payees/combine/combine_two_payees.json
# says combining also combines the renaming rules. A rule that would repeat one
# the kept payee already has (same operator and text, ignoring case) is dropped.
# The step stores the ids of the moved rules and the images of the dropped ones
# under "rules", so Undo puts every rule back on its own payee, dropped ones
# included, and Redo moves and drops them again.
class PayeeCombine
  class Invalid < StandardError; end

  # [row key, model, scope of rows in the plan]
  ROWS = {
    "tx" => ->(budget) { Transaction.where(budget_id: budget.id) },
    "sub" => ->(budget) { SubTransaction.where(transaction_id: Transaction.where(budget_id: budget.id).select(:id)) },
    "sched" => ->(budget) { ScheduledTransaction.where(budget_id: budget.id) },
    "ssub" => ->(budget) { ScheduledSubTransaction.where(scheduled_transaction_id: ScheduledTransaction.where(budget_id: budget.id).select(:id)) },
    "loc" => ->(budget) { PayeeLocation.where(payee_id: Payee.where(budget_id: budget.id).select(:id)) }
  }.freeze
  PAYEE_FIELDS = %w[name deleted].freeze
  NAME_MISSING = "Enter the name of the payee to combine into.".freeze
  TOO_FEW = "Select at least two payees to combine.".freeze
  # [engineering] The payee editors read a name that starts with "To/From", with
  # or without a space after it, as a transfer, so a payee with such a name
  # could never be chosen there.
  TRANSFER_NAME = "A payee name cannot start with \"#{PayeeText::TRANSFER_PREFIX.strip}\": the payee field uses it for transfers.".freeze

  def self.transfer_like?(name) = PayeeText.transfer?(PayeeText.trim_name(name.to_s))

  attr_reader :kept, :combined, :before, :after

  # Payees the manager lists: not deleted and not an account's transfer payee.
  def self.manageable(budget) = budget.payees.not_deleted.where(transfer_account_id: nil)

  def initialize(budget:, payee_ids:, name:)
    @budget = budget
    @payee_ids = Array(payee_ids).map(&:to_s).reject(&:blank?).uniq
    @name = name.to_s.strip
  end

  # Runs inside the caller's database transaction. Raises Invalid (nothing
  # written) or ActiveRecord::RecordNotFound for an id outside the plan.
  def call!
    raise Invalid, TOO_FEW if @payee_ids.size < 2
    raise Invalid, NAME_MISSING if @name.empty?
    raise Invalid, TRANSFER_NAME if self.class.transfer_like?(@name)

    selected = self.class.manageable(@budget).where(public_id: @payee_ids).lock.to_a
    raise ActiveRecord::RecordNotFound if selected.size != @payee_ids.size

    named = self.class.manageable(@budget).named(@name).first
    @kept = named || selected.min_by { |payee| [ payee.name.downcase, payee.id ] }
    sources = selected.reject { |payee| payee.id == @kept.id }
    raise Invalid, TOO_FEW if sources.empty?

    touched = [ @kept, *sources ]
    @before = { "payees" => images(touched), "kept" => @kept.id, "moved" => moved_ids(sources.map(&:id)), "twins" => twin_ids(touched), "rules" => rules_plan(sources) }
    sources.each { |payee| payee.update!(deleted: true) }
    @kept.restored_with = @before["twins"]
    @kept.update!(name: @name) unless @kept.name == @name
    move!(@before["moved"], to: ->(_source) { @kept.id })
    move_rules!(@before["rules"], @kept.id)
    @combined = sources
    @after = { "payees" => images(touched) }
    self
  rescue ActiveRecord::RecordInvalid => e
    raise Invalid, "#{e.record.errors.full_messages.to_sentence}."
  end

  # Undo (direction :undo) or Redo (:redo) of a recorded combine step. Raises
  # UndoHistory::Refused with nothing changed when the state moved on.
  def self.replay!(budget, step, direction)
    before = step.before
    after = step.after
    kept = before.fetch("kept")
    twins = before.fetch("twins", [])
    moved = before.fetch("moved")
    from, to = direction == :undo ? [ after, before ] : [ before, after ]
    payees = budget.payees.where(id: from["payees"].keys.map(&:to_i)).lock.index_by(&:id)
    check_payees!(payees, from["payees"])
    check_rows!(budget, moved, kept, before["payees"].keys.map(&:to_i) - [ kept ], direction)
    rules = before.fetch("rules", { "moved" => {}, "dropped" => {} })
    check_rules!(rules, kept, before["payees"].keys.map(&:to_i) - [ kept ], direction)

    if direction == :undo
      restore_payees!(payees, to["payees"], order: :kept_first, kept: kept, twins: twins)
      move_rows!(budget, moved) { |source| source.to_i }
      restore_rules!(rules)
    else
      restore_payees!(payees, to["payees"], order: :sources_first, kept: kept, twins: twins)
      move_rows!(budget, moved) { |_source| kept }
      move_rules!(rules, kept)
    end
  rescue ActiveRecord::RecordInvalid => e
    raise UndoHistory::Refused, "Nothing was changed: #{e.record.errors.full_messages.to_sentence.downcase_first}."
  end

  class << self
    private
      def check_payees!(payees, images)
        images.each do |id, image|
          payee = payees[id.to_i]
          raise UndoHistory::Refused, UndoHistory::STALE if payee.nil? || payee.attributes.slice(*PAYEE_FIELDS) != image
        end
      end

      # Undo: every moved row still points at the kept payee. Redo: every moved
      # row is back on its source, and no other row of any kind points at any
      # source, including kinds a source had no rows of when combined (a row
      # added since would be left on a deleted payee).
      def check_rows!(budget, moved, kept, sources, direction)
        moved.each do |key, by_source|
          scope = ROWS.fetch(key).call(budget)
          by_source.each do |source, ids|
            expected = direction == :undo ? kept : source.to_i
            raise UndoHistory::Refused, UndoHistory::STALE if scope.where(id: ids).where.not(payee_id: expected).exists? || scope.where(id: ids).count != ids.size
          end
        end
        return unless direction == :redo

        ROWS.each do |key, rows|
          ids = moved.fetch(key, {}).values.flatten
          raise UndoHistory::Refused, UndoHistory::STALE if rows.call(budget).where(payee_id: sources).where.not(id: ids).exists?
        end
      end

      # Undo: moved rules are on the kept payee and dropped ones are gone. Redo:
      # moved rules are back on their source, dropped ones exist as recorded, and
      # no other rule sits on a source.
      def check_rules!(rules, kept, sources, direction)
        moved = rules.fetch("moved")
        dropped = rules.fetch("dropped")
        stale = UndoHistory::STALE
        if direction == :undo
          raise UndoHistory::Refused, stale if PayeeRenameRule.where(id: moved.keys, payee_id: kept).count != moved.size
          raise UndoHistory::Refused, stale if PayeeRenameRule.where(id: dropped.keys).exists?
        else
          raise UndoHistory::Refused, stale unless moved.all? { |id, source| PayeeRenameRule.where(id: id, payee_id: source).exists? }
          raise UndoHistory::Refused, stale unless dropped.all? { |id, image| PayeeRenameRule.where(id: id).first&.attributes&.slice(*UndoPayeeRule::FIELDS) == image }
          raise UndoHistory::Refused, stale if PayeeRenameRule.where(payee_id: sources).where.not(id: moved.keys + dropped.keys).exists?
        end
      end

      # Redo: the moved rules go to the kept payee and the duplicates are removed.
      def move_rules!(rules, kept)
        PayeeRenameRule.where(id: rules.fetch("moved").keys).update_all(payee_id: kept, updated_at: Time.current)
        PayeeRenameRule.where(id: rules.fetch("dropped").keys).delete_all
      end

      # Undo: each moved rule goes back to its source, each dropped rule is recreated.
      def restore_rules!(rules)
        rules.fetch("moved").group_by { |_id, source| source }.each do |source, pairs|
          PayeeRenameRule.where(id: pairs.map(&:first)).update_all(payee_id: source, updated_at: Time.current)
        end
        rules.fetch("dropped").each { |id, image| PayeeRenameRule.new(image.merge("id" => id.to_i)).save!(validate: false) }
      end

      # A name is unique among payees that are not deleted, so the order frees a
      # name before another payee takes it.
      def restore_payees!(payees, images, order:, kept:, twins:)
        ids = images.keys.map(&:to_i).sort_by { |id| (id == kept) == (order == :kept_first) ? 0 : 1 }
        ids.each do |id|
          payee = payees.fetch(id)
          # Existing duplicates that were combined come back side by side (#459).
          payee.restored_with = ids + twins
          payee.update!(images.fetch(id.to_s))
        end
      end

      def move_rows!(budget, moved, &target)
        knowledge = budget.next_knowledge!
        moved.each do |key, by_source|
          scope = ROWS.fetch(key).call(budget)
          by_source.each do |source, ids|
            ids.each_slice(500) { |slice| touch!(scope, key, slice, target.call(source), knowledge) }
          end
        end
      end

      # Points the rows at the payee and stamps the plan knowledge so API delta
      # requests return them. A split line's parent is stamped too, as the API
      # returns split lines inside their parent.
      def touch!(scope, key, ids, payee_id, knowledge)
        rows = scope.where(id: ids)
        case key
        when "ssub"
          ScheduledTransaction.where(id: rows.select(:scheduled_transaction_id)).update_all(knowledge: knowledge)
          rows.update_all(payee_id: payee_id, updated_at: Time.current)
        when "sub"
          Transaction.where(id: rows.select(:transaction_id)).update_all(knowledge: knowledge)
          rows.update_all(payee_id: payee_id, knowledge: knowledge, updated_at: Time.current)
        else
          rows.update_all(payee_id: payee_id, knowledge: knowledge, updated_at: Time.current)
        end
      end
  end

  private
    def images(payees) = payees.to_h { |payee| [ payee.id.to_s, payee.reload.attributes.slice(*PAYEE_FIELDS) ] }

    def twin_ids(payees)
      keys = payees.map { |payee| NameCheck.key(payee.name) }.reject(&:empty?).uniq
      @budget.payees.not_deleted.where.not(id: payees.map(&:id)).where("name_key(payees.name) IN (?)", keys).order(:id).ids
    end

    def moved_ids(source_ids)
      ROWS.to_h do |key, scope|
        pairs = scope.call(@budget).where(payee_id: source_ids).order(:id).pluck(:payee_id, :id)
        [ key, pairs.group_by(&:first).to_h { |source, rows| [ source.to_s, rows.map(&:last) ] } ]
      end
    end

    def rules_plan(sources)
      seen = @kept.rename_rules.reload.to_set { |rule| [ rule.operator, rule.key ] }
      plan = { "moved" => {}, "dropped" => {} }
      PayeeRenameRule.where(payee_id: sources.map(&:id)).order(:id).each do |rule|
        if seen.add?([ rule.operator, rule.key ])
          plan["moved"][rule.id.to_s] = rule.payee_id
        else
          plan["dropped"][rule.id.to_s] = rule.attributes.slice(*UndoPayeeRule::FIELDS)
        end
      end
      plan
    end

    def move_rules!(rules, kept) = self.class.send(:move_rules!, rules, kept)

    def move!(moved, to:)
      self.class.send(:move_rows!, @budget, moved) { |source| to.call(source) }
    end
end
