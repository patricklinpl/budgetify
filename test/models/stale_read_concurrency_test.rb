require "test_helper"

# #472 decision 4: the other writes that reverse or post an amount from a row
# read earlier, each run on two real connections on the file test database.
# [engineering] Not transactional: each thread needs its own connection and
# must see the other's commits. Synthetic data.
#
# Each side is a factory. A thread builds what its request would have read
# before its database transaction (a looked-up row, a loaded draft or step),
# both wait until both have built, and then both run, so the stale read
# happens on every run. The assertions hold for either order: they never say
# which request finished first.
class StaleReadConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  WAIT = 5 # seconds

  setup do
    @user = User.create!(email_address: "stale-read@example.com", password: "password123")
    @plan = PlanLifecycle.create_plan(@user, name: "Stale read plan")
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    @category = @plan.category_groups.create!(name: "Bills").categories.create!(budget: @plan, name: "Rent")
    @today = Date.current
  end

  teardown do
    if @plan
      Transaction.where(budget_id: @plan.id).update_all(transfer_transaction_id: nil, matched_transaction_id: nil)
      ScheduledSubTransaction.where(scheduled_transaction_id: @plan.scheduled_transactions.select(:id)).delete_all
      @plan.scheduled_transactions.delete_all
      SubTransaction.where(transaction_id: Transaction.where(budget_id: @plan.id).select(:id)).delete_all
      UndoStep.where(budget_id: @plan.id).delete_all
      ImportDraft.where(budget_id: @plan.id).delete_all
      Transaction.where(budget_id: @plan.id).delete_all
    end
    User.find_by(id: @user&.id)&.destroy!
  end

  test "Enter Now pressed twice for one date posts once" do
    scheduled = schedule(date_next: @today + 1)
    enter = lambda do
      row = ScheduledTransaction.find(scheduled.id)
      -> { ScheduledEntry.new(@plan).enter_now!(row, expected: row.date_next.iso8601) }
    end
    results = race(enter, enter)

    assert_equal [ :ok, ScheduledEntry::Unsupported ], results.sort_by(&:to_s).reverse
    assert_equal 1, live_rows.count
    assert_balances_match_live_rows
  end

  test "the automatic posting against Enter Now posts a due schedule once" do
    scheduled = schedule(date_next: @today)
    posting = -> { -> { ScheduledPosting.new(@today).run! } }
    enter = lambda do
      row = ScheduledTransaction.find(scheduled.id)
      -> { ScheduledEntry.new(@plan).enter_now!(row, expected: row.date_next.iso8601) }
    end
    race(posting, enter)

    assert_equal 1, live_rows.count
    assert_balances_match_live_rows
  end

  test "a schedule deleted while it posts is not posted after its deletion" do
    scheduled = schedule(date_next: @today)
    posting = -> { -> { ScheduledPosting.new(@today).run! } }
    delete = lambda do
      row = ScheduledTransaction.find(scheduled.id)
      -> { ScheduledTransaction.transaction { row.lock!; row.update!(deleted: true) } }
    end
    race(posting, delete)

    assert ScheduledTransaction.uncached { ScheduledTransaction.find(scheduled.id).deleted }
    assert_operator live_rows.count, :<=, 1
    assert_balances_match_live_rows
  end

  test "the escrow hold line removed from a loan loaded before another write keeps that write" do
    loan = Account.open!(budget: @plan, attributes: { "name" => "House loan", "type" => "mortgage", "balance" => -500_000, "interest_rate" => 6, "minimum_payment" => 20_000, "escrow" => 30_000 })
    loan.sync_escrow_hold!(30_000)
    wrote = Queue.new
    remove = lambda do
      account = @plan.accounts.find_by!(public_id: loan.public_id) # the request's lookup, before the other write
      lambda do
        wrote.pop(timeout: WAIT)
        account.sync_escrow_hold!(nil)
      end
    end
    fee = lambda do
      lambda do
        loan_row = TransactionWriter.new(@plan).persist_new!(TransactionWriter.new(@plan).build("account_id" => loan.public_id, "date" => @today.iso8601, "amount" => -7_000))
        wrote << loan_row.id
      end
    end
    assert_equal [ :ok, :ok ], race(remove, fee)

    assert_equal 0, live_rows.where(account_id: loan.id, loan_kind: Account::ESCROW_HOLD_KIND).count
    assert_equal(-507_000, Account.uncached { Account.find(loan.id).balance })
    assert_balances_match_live_rows
  end

  test "the same CSV file committed twice at once writes once" do
    csv = "Date,Payee,Memo,Outflow,Inflow\n#{@today.iso8601},Bank Cafe,card,4.50,\n"
    settings = { date_format: "iso", amount_format: "point" }
    draft = ImportDraft.create!(user: @user, budget: @plan, account: @checking, filename: "bank.csv", data: csv, settings_json: settings.to_json)
    digest = CsvImportCommit.digest(CsvImport.plan(csv, account: @checking, date_format: :iso, amount_format: :point))
    commit = lambda do
      loaded = ImportDraft.find(draft.id)
      history = UndoHistory.new(user: @user, budget: @plan, session_key: "s#{SecureRandom.hex(2)}", token: "t")
      -> { CsvImportCommit.new(budget: @plan, account: Account.find(@checking.id), draft: loaded, user: @user, history: history, digest: digest).call }
    end
    results = race(commit, commit)

    assert_equal [ :ok, CsvImportCommit::Refused ], results.sort_by(&:to_s).reverse
    assert_equal 1, live_rows.where(import_id: "CSV:-4500:#{@today.iso8601}:1").count
    assert_balances_match_live_rows
  end

  test "the same Undo step undone twice at once reverses once" do
    history = UndoHistory.new(user: @user, budget: @plan, session_key: "s", token: "t")
    TransactionWriter.new(@plan, history: history).persist_new!(TransactionWriter.new(@plan).build(
      "account_id" => @checking.public_id, "date" => @today.iso8601, "amount" => -10_000, "category_id" => @category.public_id))
    undo = lambda do
      step = history.steps.where(undone: false).order(position: :desc).first
      -> { history.send(:apply!, step, from: step.after, to: step.before, undone: true) }
    end
    results = race(undo, undo)

    assert_equal [ :ok, UndoHistory::Refused ], results.sort_by(&:to_s).reverse
    assert_equal 0, live_rows.where(amount: -10_000).count
    assert_balances_match_live_rows
  end

  test "an Undo against a delete of the same row leaves the figures equal to the live rows" do
    history = UndoHistory.new(user: @user, budget: @plan, session_key: "s", token: "t")
    row = TransactionWriter.new(@plan, history: history).persist_new!(TransactionWriter.new(@plan).build(
      "account_id" => @checking.public_id, "date" => @today.iso8601, "amount" => -10_000, "category_id" => @category.public_id))
    undo = lambda do
      step = history.steps.where(undone: false).order(position: :desc).first
      -> { history.send(:apply!, step, from: step.after, to: step.before, undone: true) }
    end
    delete = lambda do
      found = Transaction.find(row.id)
      -> { Transaction.transaction { TransactionWriter.new(@plan).destroy!(found) } }
    end
    results = race(undo, delete)

    assert_includes results, :ok
    assert_equal 0, live_rows.where(amount: -10_000).count
    assert_balances_match_live_rows
  end

  test "Update Balance to one target pressed twice records one adjustment" do
    adjust = lambda do
      account = @plan.accounts.find_by!(public_id: @checking.public_id)
      -> { account.adjust_balance!(150_000) }
    end
    race(adjust, adjust)

    assert_equal 1, live_rows.where(payee_id: @plan.payees.where(name: Account::ADJUSTMENT_PAYEE_NAME).select(:id)).count
    assert_equal 150_000, Account.uncached { Account.find(@checking.id).balance }
    assert_balances_match_live_rows
  end

  test "reconcile pressed twice at once writes one adjustment" do
    reconcile = lambda do
      account = @plan.accounts.find_by!(public_id: @checking.public_id)
      -> { account.reconcile!(entered: 130_000) }
    end
    race(reconcile, reconcile)

    assert_equal 1, live_rows.where(payee_id: @plan.payees.where(name: Account::RECONCILIATION_PAYEE_NAME).select(:id)).count
    assert_balances_match_live_rows
  end

  test "close pressed twice at once zeroes the balance once" do
    close = lambda do
      account = @plan.accounts.find_by!(public_id: @checking.public_id)
      -> { account.close! }
    end
    race(close, close)

    assert_equal 0, Account.uncached { Account.find(@checking.id).balance }
    assert_balances_match_live_rows
  end

  # #457 A split and another amount, each from a row looked up before the other
  # was saved. Whichever runs first, the stored lines add up to the stored row.
  test "a row split while another request changes its amount or memo keeps lines that add up" do
    house = Account.open!(budget: @plan, attributes: { "name" => "House", "type" => "otherAsset", "balance" => 0 })
    split = ->(total) { { "amount" => total, "subtransactions" => [ { "amount" => total + 10_000, "category_id" => @category.public_id }, { "amount" => -10_000 } ] } }
    others = {
      "the same amount and a memo, from the row opposite" => [ :transfer_transaction, { "amount" => 50_000, "memo" => "x" }, {} ],
      "the old amount and a memo, from the register form" => [ :itself, { "amount" => -50_000, "memo" => "x" }, {} ],
      "another amount, through v1" => [ :itself, { "amount" => -70_000 }, { api_rules: true } ]
    }
    others.each do |name, (side, attributes, options)|
      # Both orders, three times each: the split may start first or last.
      [ false, true ].product([ 1, 2, 3 ]).each do |edited_first, _|
        row = TransactionWriter.new(@plan).then do |w|
          w.persist_new!(w.build({ "account_id" => @checking.public_id, "date" => @today.iso8601, "amount" => -50_000, "transfer_account_id" => house.public_id }))
        end
        relined = lambda do
          found = Transaction.find(row.id)
          -> { Transaction.transaction { TransactionWriter.new(@plan).update!(found, split.(-25_000), rebuild_subs: true) } }
        end
        edited = lambda do
          found = Transaction.find(row.id).public_send(side)
          -> { Transaction.transaction { TransactionWriter.new(@plan).update!(found, attributes, rebuild_subs: false, **options) } }
        end
        results = race(*(edited_first ? [ edited, relined ] : [ relined, edited ]))

        assert_empty results - [ :ok, TransactionWriter::Invalid ], name
        assert_empty Transaction.uncached { @plan.transactions.unbalanced_splits.to_a }, name
        assert_balances_match_live_rows
      end
    end
  end

  test "a v1 split with no amount against another amount keeps lines that add up" do
    row = TransactionWriter.new(@plan).then do |w|
      w.persist_new!(w.build({ "account_id" => @checking.public_id, "date" => @today.iso8601, "amount" => -50_000, "category_id" => @category.public_id }))
    end
    relined = lambda do
      found = Transaction.find(row.id)
      -> { Transaction.transaction { TransactionWriter.new(@plan).update!(found, { "subtransactions" => [ { "amount" => -20_000 }, { "amount" => -30_000 } ] }, rebuild_subs: true, api_rules: true) } }
    end
    changed = lambda do
      found = Transaction.find(row.id)
      -> { Transaction.transaction { TransactionWriter.new(@plan).update!(found, { "amount" => -70_000 }, rebuild_subs: true, api_rules: true) } }
    end
    results = race(relined, changed)

    assert_empty results - [ :ok, TransactionWriter::Invalid ]
    assert_empty Transaction.uncached { @plan.transactions.unbalanced_splits.to_a }
    assert_balances_match_live_rows
  end

  private
    def schedule(date_next:)
      @plan.scheduled_transactions.create!(account: @checking, date_first: date_next, date_next: date_next, frequency: "monthly",
        amount: -5_000, payee: @plan.payees.create!(name: "Landlord"), category: @category)
    end

    def live_rows = Transaction.uncached { Transaction.where(budget_id: @plan.id, deleted: false, opening_balance: false) }

    def assert_balances_match_live_rows
      Account.uncached do
        @plan.accounts.reload.each do |account|
          live = Transaction.where(account_id: account.id, deleted: false)
          assert_equal [ live.sum(:amount), live.where.not(cleared: "uncleared").sum(:amount), live.where(cleared: "uncleared").sum(:amount) ],
            [ account.balance, account.cleared_balance, account.uncleared_balance ], "balances of #{account.name}"
        end
      end
    end

    # Runs each factory on its own connection and returns what each request
    # did in the order given: :ok or the error class it ended with.
    def race(*factories)
      state = { mutex: Mutex.new, built: 0 }
      threads = factories.map do |factory|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            ActiveRecord::Base.cache do # the query cache is on for a request
              action = factory.call
              state[:mutex].synchronize { state[:built] += 1 }
              deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + WAIT
              sleep 0.005 until state[:mutex].synchronize { state[:built] >= factories.size } || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
              begin
                action.call
                :ok
              rescue StandardError => e
                e.class
              end
            end
          end
        end
      end
      threads.map(&:value)
    end
end
