require "test_helper"
require_relative "../test_helpers/ledger_invariants"

# #456 #457 A seeded generator of short histories over cash, savings, card and
# tracking accounts: ordinary rows, splits, transfers, split transfers to
# tracking accounts, rows saved the old way (categorized on-budget transfers
# with lines, written straight to the tables), edits and deletes from both
# sides, Undo and Redo. After every step the stored figures are the sums of the
# live rows and lines, and no split saved by the writer has lines that do not
# add up. Undoing everything gives the first state back, redoing everything the
# last. A seed is printed when a history fails, to be replayed with SEEDS=<n>.
class SplitLedgerGeneratorTest < ActiveSupport::TestCase
  include LedgerInvariants

  # 40 histories of three steps, in four tests so that a parallel run spreads
  # them over its workers. Seeds 1 to 30 already fail on the writers from before
  # #457 and #456; SEEDS=41,42,... runs others.
  PARTS = 4
  PER_PART = 10
  STEPS = 3

  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Generated")
    @accounts = {
      checking: @plan.accounts.create!(name: "Checking", type: "checking"),
      savings: @plan.accounts.create!(name: "Savings", type: "savings"),
      cash: @plan.accounts.create!(name: "Cash", type: "cash"),
      card: @plan.accounts.create!(name: "Card", type: "creditCard"),
      house: @plan.accounts.create!(name: "House", type: "otherAsset", on_budget: false),
      pension: @plan.accounts.create!(name: "Pension", type: "otherAsset", on_budget: false)
    }
    group = @plan.category_groups.create!(name: "Everyday")
    @categories = %w[Groceries Dining Fuel].map { |name| group.categories.create!(budget: @plan, name: name) }
    @history = UndoHistory.new(user: @user, budget: @plan, session_key: "gen", token: "gen")
    @writer = TransactionWriter.new(@plan, history: @history)
    @today = Date.current
  end

  PARTS.times do |part|
    test "generated histories keep every figure equal to the rows and lines, and Undo and Redo exact (part #{part + 1} of #{PARTS})" do
      seeds = ENV["SEEDS"] ? ENV["SEEDS"].split(",").map(&:to_i) : ((part * PER_PART + 1)..((part + 1) * PER_PART)).to_a
      seeds = [] if ENV["SEEDS"] && part.positive?
      seeds.each do |seed|
        Transaction.transaction(requires_new: true) do
          run_history(seed)
          raise ActiveRecord::Rollback
        end
      end
    end
  end

  private
    def run_history(seed)
      @rng = Random.new(seed)
      @started_off = []
      @label = "seed #{seed}"
      seed_old_rows
      first = ledger_figures(@plan)
      assert_ledger_consistent(@plan, except: @started_off, label: "#{@label} start")
      STEPS.times do |index|
        @label = "seed #{seed} step #{index}"
        one_step
        assert_ledger_consistent(@plan, except: @started_off, label: @label)
      end
      @label = "seed #{seed} end"
      redo_all
      last = ledger_figures(@plan)
      undo_all
      assert_same_figures first, ledger_figures(@plan), "#{@label}: undoing everything gives the first state"
      assert_ledger_consistent(@plan, except: @started_off, label: "#{@label} undone")
      redo_all
      assert_same_figures last, ledger_figures(@plan), "#{@label}: redoing everything gives the last state"
      assert_ledger_consistent(@plan, except: @started_off, label: "#{@label} redone")
    end

    def pick(list) = list.empty? ? nil : list[@rng.rand(list.size)]
    def amount = -1_000 * @rng.rand(1..9)
    def date = @today - @rng.rand(0..40)
    def budget_accounts = @accounts.values_at(:checking, :savings, :cash, :card)
    def tracking_accounts = @accounts.values_at(:house, :pension)

    # Rows saved before #437 and #445: a categorized transfer between on-budget
    # accounts with lines, a split in a tracking account, and a split whose
    # lines were already off.
    def seed_old_rows
      if @rng.rand < 0.5
        from, to = @accounts.values_at(:checking, :savings).shuffle(random: @rng)
        old_row(from, to, -(total = 2_000 * @rng.rand(1..5)), [ -total / 2, -total + (total / 2) ], pair_category: pick(@categories))
      end
      if @rng.rand < 0.3
        old_row(@accounts[:house], @accounts[:checking], -10_000, [ -4_000, -6_000 ], pair_category: nil)
      end
      return unless @rng.rand < 0.3

      row = old_row(@accounts[:cash], nil, -9_000, [ -4_000, -5_000 ], pair_category: nil)
      @writer.effects!(row, -1)
      row.sub_transactions.last.update_columns(amount: -3_000)
      @writer.effects!(row.reload, +1)
      @started_off << row.public_id
    end

    def old_row(account, other, total, amounts, pair_category:)
      row = @plan.transactions.create!(account: account, date: @today, amount: total, transfer_account: other, payee: other&.transfer_payee, cleared: "cleared")
      amounts.each { |part| row.sub_transactions.create!(amount: part, category: pick(@categories)) }
      if other
        pair = @plan.transactions.create!(account: other, date: @today, amount: -total, transfer_account: account, payee: account.transfer_payee,
          cleared: "cleared", category: pair_category, transfer_transaction: row)
        row.update_columns(transfer_transaction_id: pair.id)
        @writer.effects!(pair, +1)
      end
      @writer.effects!(row.reload, +1)
      row
    end

    def live_rows = @plan.transactions.not_deleted.where(loan_kind: nil).order(:id).to_a

    def one_step
      before = ledger_figures(@plan)
      kind = pick(%i[expense expense split split transfer tracking_split tracking_split edit edit edit edit delete undo undo redo])
      refused = false
      begin
        Transaction.transaction(requires_new: true) { send("step_#{kind}") }
      rescue TransactionWriter::Invalid, UndoHistory::Refused
        refused = true
      end
      assert_same_figures before, ledger_figures(@plan), "#{@label}: a refused #{kind} changed something" if refused
    end

    def step_expense
      account = pick(@accounts.values)
      category = pick(@categories) unless tracking_accounts.include?(account)
      add("account_id" => account.public_id, "date" => date.iso8601, "amount" => amount, "category_id" => category&.public_id, "cleared" => pick(%w[cleared uncleared]))
    end

    def step_split
      account = pick(budget_accounts)
      add("account_id" => account.public_id, "date" => date.iso8601, "amount" => (parts = split_parts).sum { |part| part["amount"] }, "subtransactions" => parts)
    end

    def step_transfer
      from, to = @accounts.values.sample(2, random: @rng)
      add("account_id" => from.public_id, "date" => date.iso8601, "amount" => amount, "transfer_account_id" => to.public_id)
    end

    def step_tracking_split
      add("account_id" => pick(budget_accounts).public_id, "date" => date.iso8601, "amount" => (parts = split_parts).sum { |part| part["amount"] },
        "transfer_account_id" => pick(tracking_accounts).public_id, "subtransactions" => parts)
    end

    def split_parts = Array.new(@rng.rand(2..3)) { { "amount" => amount, "category_id" => pick(@categories).public_id } }

    def add(attributes)
      @writer.persist_new!(@writer.build(attributes))
    end

    def step_edit
      row = pick(live_rows)
      return if row.nil?

      split = row.sub_transactions.not_deleted.any?
      change = case @rng.rand(8)
      when 0 then { "memo" => "m#{@rng.rand(9)}" }
      when 1 then { "date" => date.iso8601 }
      when 2 then { "cleared" => pick(%w[cleared uncleared]), "approved" => true }
      when 3 then { "amount" => amount }
      when 4 then { "transfer_account_id" => pick(@accounts.values - [ row.account ]).public_id }
      when 5 then { "payee_name" => "Shop" }
      when 6 then split ? { "amount" => (parts = split_parts).sum { |part| part["amount"] }, "subtransactions" => parts } : { "memo" => "plain" }
      else { "flag_color" => "red" }
      end
      @writer.update!(row, change, rebuild_subs: true)
    end

    def step_delete
      row = pick(live_rows)
      @writer.destroy!(row) if row
    end

    def step_undo = (@history.undo! if @history.can_undo?)
    def step_redo = (@history.redo! if @history.can_redo?)

    def undo_all = Transaction.transaction { @history.undo! while @history.can_undo? }
    def redo_all = Transaction.transaction { @history.redo! while @history.can_redo? }
end
