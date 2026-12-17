require "test_helper"

# Every live card row, and every live line of a card split, is divided into a
# debt part and a cash part from the balance before and after it (#399, #433).
# Generated splits, and generated histories of two cards and a checking account
# with transfers of every kind between them (#435, #437) and same-date rows
# (#440), so a new combination cannot create or lose money unseen. Synthetic
# data; no committed fixture records these splits or histories [unverified].
class CardLinePartsTest < ActiveSupport::TestCase
  DEC = Date.new(2026, 12, 1)
  AMOUNTS = [ -60_000, -50_000, 20_000, 50_000, 150_000 ].freeze
  KEYS = %i[groceries fuel inflow].freeze
  BALANCES = [ -100_000, 0, 30_000, 100_000 ].freeze
  LINES = AMOUNTS.product(KEYS).freeze
  SPLITS = (LINES.product(LINES) + LINES.product(LINES, LINES)).freeze
  CASES = BALANCES.product(SPLITS).freeze
  # All 14,400 take minutes, so CI runs a fixed sample of them. The stride is
  # coprime to the 15 kinds of line, so every kind appears in every position.
  SAMPLE = 0.step(CASES.size - 1, 689).map { |index| CASES[index] }.freeze
  # Seeded, so a failure names a history that can be run again.
  HISTORIES = 207
  STEPS = 3
  # Undo and Redo are replayed on every UNDO_EVERY-th history; recording steps
  # for all of them would take the test past CI's ten seconds.
  UNDO_EVERY = 5
  OPENINGS = [ -100_000, 0, 60_000 ].freeze
  SIZES = [ 20_000, 50_000, 100_000, 160_000 ].freeze
  DATES = [ 10, 10, 10, 11 ].map { |day| Date.new(2026, 12, day) }.freeze
  KINDS = %i[purchase purchase refund payment advance card_to_card card_to_card edit delete].freeze
  # Assigned amounts. Fuel gets little, so the sample has uncovered purchases.
  ASSIGNED = { groceries: 100_000, fuel: 40_000 }.freeze

  setup do
    travel_to Time.zone.local(2026, 12, 15, 12)
    user = User.create!(email_address: "card-lines@example.com", password: "password123")
    @plan = PlanLifecycle.create_plan(user, name: "Card lines")
    group = @plan.category_groups.create!(name: "Line test")
    @categories = {
      groceries: group.categories.create!(budget: @plan, name: "Groceries test"),
      fuel: group.categories.create!(budget: @plan, name: "Fuel test"),
      inflow: @plan.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    }
    ASSIGNED.each { |key, amount| @categories[key].month_categories.find_or_initialize_by(month: DEC).update!(budgeted: amount) }
    @checking = open_account "Checking", "checking", 1_000_000
  end

  # The identity, for one month and one card:
  #
  #   Ready to Assign + every category's available + the payment category
  #     + each category's uncovered card spending
  #   = cash + the card balance, if above zero
  #
  # A line's cash part moves the card balance above zero and stays in its
  # category (or Ready to Assign). Its debt part moves from its category to
  # the payment category, which cancels in the sum. The exception is a
  # category that ends the month overspent: the credit part of its shortfall,
  # min(shortfall, the category's net new debt), is already negative in the
  # category's available and is also withheld from the payment category, so
  # it is added back once. Cash overspending needs no term, because it is
  # deducted from Ready to Assign only in the following month.
  test "generated splits keep the plan's money, and match the same lines as separate rows" do
    on_cards(SAMPLE) do |card, opening, lines|
      label = "card at #{opening / 1000}: #{lines.map { |amount, key| "#{amount / 1000} #{key}" }.join(', ')}"
      split = measure(card, lines, split: true, label: label)
      rows = measure(card, lines, split: false, label: label)
      assert_equal rows, split, "split and rows differ, #{label}"

      assert_identity opening, lines, split, label
    end
  end

  # The same identity for two cards, after every step: purchases and refunds
  # in two categories, payments from checking, advances to it, transfers
  # between the cards entered from either side, edits and deletes. Transfers
  # are sent with a category, which the writer drops (#437). The last step is
  # then undone and redone.
  # One test per starting balance of the first card, so parallel workers
  # share them: each takes a few seconds.
  OPENINGS.each_with_index do |first, position|
    test "generated histories of two cards, the first at #{first / 1000}, keep the plan's money after every step, Undo and Redo" do
      run_histories first, position
    end
  end

  private
    def run_histories(first, position)
      wrong = []
      # Only the two categories under test, so each check reads a small plan.
      @plan.categories.where(internal: false, payment_account_id: nil).where.not(id: @categories.values.map(&:id)).update_all(deleted: true)
      OPENINGS.each_with_index do |second, column|
        openings = [ first, second ]
        group = position * OPENINGS.size + column
        ActiveRecord::Base.transaction(requires_new: true) do
          cards = travel_to(Time.zone.local(2026, 11, 30, 12)) do
            openings.each_with_index.map { |opening, index| open_account "Card #{index}", "creditCard", opening }
          end
          (group...HISTORIES).step(OPENINGS.size**2) do |seed|
            Rails.logger.silence(Logger::FATAL) do
              ActiveRecord::Base.transaction(requires_new: true) do
                run_history(seed, openings, cards, wrong)
                raise ActiveRecord::Rollback
              end
            end
          end
          raise ActiveRecord::Rollback
        end
      end
      assert wrong.empty?, "money was lost or created #{wrong.size} times:\n#{wrong.first(20).join("\n")}"
    end

    def run_history(seed, openings, cards, wrong)
      random = Random.new(seed)
      history = UndoHistory.new(user: @plan.user, budget: @plan, session_key: "generated", token: "seed-#{seed}") if (seed % UNDO_EVERY).zero?
      writer = TransactionWriter.new(@plan, history: history)
      steps = []
      STEPS.times do
        steps << step!(random, writer, cards)
        check wrong, cards, "seed #{seed}, cards at #{openings.map { |o| o / 1000 }.join(' and ')}: #{steps.join('; ')}"
      end
      return unless history&.can_undo?

      after = plan_state(cards)
      history.undo!
      check wrong, cards, "seed #{seed}, undone: #{steps.join('; ')}"
      history.redo!
      redone = plan_state(cards)
      wrong << "seed #{seed}, redo gave #{redone} instead of #{after}: #{steps.join('; ')}" unless redone == after
    end

    def step!(random, writer, cards)
      kind = KINDS.sample(random: random)
      size = SIZES.sample(random: random)
      card, other = cards.shuffle(random: random)
      key = ASSIGNED.keys.sample(random: random)
      date = DATES.sample(random: random)
      existing = @plan.transactions.not_deleted.where(opening_balance: false).order(:id).to_a
      kind = :purchase if existing.empty? && %i[edit delete].include?(kind)
      case kind
      when :purchase then add(writer, card, -size, date, "category_id" => @categories[key].public_id)
      when :refund then add(writer, card, size, date, "category_id" => @categories[key].public_id)
      when :payment, :advance
        # From either side, with a category that must not be kept.
        amount = kind == :payment ? size : -size
        from, to, signed = random.rand(2).zero? ? [ card, @checking, amount ] : [ @checking, card, -amount ]
        add(writer, from, signed, date, "payee_id" => to.transfer_payee.public_id, "category_id" => @categories[key].public_id)
      when :card_to_card
        signed = random.rand(2).zero? ? -size : size
        add(writer, card, signed, date, "payee_id" => other.transfer_payee.public_id, "category_id" => @categories[key].public_id)
      when :edit
        row = existing.sample(random: random)
        amount = row.amount.negative? ? -size : size
        ActiveRecord::Base.transaction { writer.update!(row, { "amount" => amount, "date" => date.iso8601, "category_id" => row.category&.public_id }, rebuild_subs: false) }
      when :delete
        ActiveRecord::Base.transaction { writer.destroy!(existing.sample(random: random)) }
      end
      "#{kind} #{size / 1000} on #{date.day}"
    end

    def add(writer, account, amount, date, attributes)
      ActiveRecord::Base.transaction do
        writer.persist_new!(writer.build({ "account_id" => account.reload.public_id, "date" => date.iso8601, "amount" => amount, "cleared" => "cleared" }.merge(attributes)))
      end
    end

    # Ready to Assign, the two categories' available and the two payment
    # categories', and each category's card debt, from one ledger read. Every
    # row is in December and nothing is assigned to a payment category, so its
    # available is its December activity.
    def plan_state(cards)
      funding = CreditCardFunding.new(@plan)
      ledger = CreditCardLedger.new(@plan)
      activity = MonthCategory.where(month: DEC, category_id: @categories.values.map(&:id)).pluck(:category_id, :activity).to_h
      [ MonthSerializer.new(@plan, DEC).as_json.fetch(:to_be_budgeted),
        ASSIGNED.map { |key, assigned| assigned + activity[@categories[key].id].to_i },
        cards.map { |card| funding.payment_activity(card.id, DEC) },
        ASSIGNED.keys.map { |key| ledger.category_credit_activity(@categories[key].id, DEC) } ]
    end

    def check(wrong, cards, label)
      ready, available, payments, debt = ActiveRecord::Base.cache { plan_state(cards) }
      uncovered = available.zip(debt).sum { |left, borrowed| [ [ -left, 0 ].max, [ -borrowed, 0 ].max ].min }
      balances = Account.where(id: [ @checking.id, *cards.map(&:id) ]).pluck(:id, :balance).to_h
      exists = balances.sum { |id, balance| id == @checking.id ? balance : [ balance, 0 ].max }
      shown = ready + available.sum + payments.sum + uncovered
      wrong << "#{label}: expected #{exists / 1000}, got #{shown / 1000}" unless exists == shown
      categorized = @plan.transactions.not_deleted.where.not(category_id: nil).where.not(transfer_account_id: nil).count
      wrong << "#{label}: #{categorized} transfers kept a category" unless categorized.zero?
    end

    # Opens one card for each starting balance; every case is rolled back to it.
    def on_cards(cases)
      cases.group_by(&:first).each do |opening, group|
        ActiveRecord::Base.transaction(requires_new: true) do
          card = travel_to(Time.zone.local(2026, 11, 30, 12)) { open_account "Visa", "creditCard", opening }
          group.each { |_opening, events| yield card, opening, events }
          raise ActiveRecord::Rollback
        end
      end
    end

    def assert_identity(opening, lines, result, label)
      expected, actual = identity(opening, lines, result)
      assert_equal expected, actual, "money was lost or created, #{label}"
    end

    # Both sides of the identity: the money that exists, and what the plan shows.
    def identity(opening, lines, result)
      debt = Hash.new(0)
      balance = opening
      lines.each do |amount, key|
        debt[key] += [ balance + amount, 0 ].min - [ balance, 0 ].min
        balance += amount
      end
      uncovered = ASSIGNED.keys.sum { |key| [ [ -result[key], 0 ].max, [ -debt[key], 0 ].max ].min }
      [ 1_000_000 + [ balance, 0 ].max, result.values.sum + uncovered ]
    end

    def measure(card, lines, split:, label:)
      result = nil
      ActiveRecord::Base.transaction(requires_new: true) do
        [ card, @checking ].each(&:reload)
        if split
          write card, lines.sum(&:first), "subtransactions" => lines.map { |amount, key| { "amount" => amount, "category_id" => @categories[key].public_id } }
        else
          # On successive dates: same-date rows are walked outflows first (#440).
          lines.each_with_index do |(amount, key), index|
            write card, amount, "category_id" => @categories[key].public_id, "date" => (DEC + index).iso8601
          end
        end

        ledger = CreditCardLedger.new(@plan)
        ids = @categories.values_at(*ASSIGNED.keys).map(&:id)
        bulk = ledger.category_credit_activity_for_month(ids, DEC)
        assert_equal ids.map { |id| ledger.category_credit_activity(id, DEC) }, ids.map { |id| bulk[id] }, "single and bulk differ, #{label}"

        payment = @plan.categories.find_by!(payment_account_id: card.id)
        result = { ready: MonthSerializer.new(@plan, DEC).as_json[:to_be_budgeted] }
        ASSIGNED.each_key { |key| result[key] = balance_of(@categories[key]) }
        result[:payment] = balance_of(payment)
        raise ActiveRecord::Rollback
      end
      result
    end

    def balance_of(category)
      CategorySerializer.as_json(category.reload, month: DEC)[:balance]
    end

    def open_account(name, type, balance)
      Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance })
    end

    def write(account, amount, attributes)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build({ "account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => amount, "cleared" => "cleared" }.merge(attributes)))
    end
end
