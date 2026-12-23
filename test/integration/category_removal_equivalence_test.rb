require "test_helper"

# Issue #484: category deletion moves rows in bulk. The result must equal the
# row-by-row result it replaced. Each case builds two identical generated
# plans. It deletes from one with RowByRowRemoval and from the other with
# CategoryRemoval. Then it compares the stored rows, the deletion report, the
# v1 delta reads from the same cursor, and the full month and category reads.
class CategoryRemovalEquivalenceTest < ActionDispatch::IntegrationTest
  # The row-by-row migration and refund as they were before #551 and #484:
  # one save per ledger row, schedule, month row and movement.
  class RowByRowRemoval < CategoryRemoval
    private
      def return_money!(budget)
        MonthCategory.where(category_id: @categories.map(&:id)).where.not(budgeted: 0).order(:category_id, :month).each do |row|
          MonthAssignment.record_movement(budget, row.category, row.month, -row.budgeted, @user)
        end
      end

      def migrate!(budget)
        ids = @categories.map(&:id)
        Transaction.not_deleted.where(category_id: ids).find_each { |t| t.update!(category_id: @replacement.id) }
        SubTransaction.not_deleted.where(category_id: ids).find_each { |s| s.update!(category_id: @replacement.id) }
        ScheduledTransaction.not_deleted.where(category_id: ids).find_each { |s| s.update!(category_id: @replacement.id) }
        lines = ScheduledSubTransaction.where(category_id: ids).includes(:scheduled_transaction).to_a
        lines.each { |s| s.update!(category_id: @replacement.id) }
        lines.map(&:scheduled_transaction).uniq.each(&:save!)
        MonthCategory.where(category_id: ids).find_each do |row|
          target = MonthCategory.find_or_initialize_by(category_id: @replacement.id, month: row.month)
          target.budgeted = target.budgeted.to_i + row.budgeted
          target.activity = target.activity.to_i + row.activity
          target.credit_activity = target.credit_activity.to_i + row.credit_activity
          target.save!
          next if row.budgeted.zero?

          group = budget.money_movement_groups.create!(group_created_at: Time.current, month: row.month, performed_by_user: @user)
          budget.money_movements.create!(
            money_movement_group: group, month: row.month, moved_at: Time.current, performed_by_user: @user, amount: row.budgeted.abs,
            from_category: row.budgeted.positive? ? row.category : @replacement, to_category: row.budgeted.positive? ? @replacement : row.category
          )
        end
      end
  end

  DELTAS = %w[transactions scheduled_transactions categories money_movements money_movement_groups months accounts].freeze
  SEEDS = [ 484, 1_001, 20_261 ].freeze

  setup { @base = Time.current.change(usec: 0) }

  SEEDS.each do |seed|
    test "a group moved to a replacement matches the row-by-row result (seed #{seed})" do
      assert_equivalent(seed, history: true) { |plan| [ :group, plan.category_groups.find_by!(name: "Outgoing"), plan.categories.find_by!(name: "Replacement") ] }
    end

    test "one category moved to a replacement matches the row-by-row result (seed #{seed})" do
      assert_equivalent(seed, history: true) { |plan| [ :category, plan.categories.find_by!(name: "Source 1"), plan.categories.find_by!(name: "Replacement") ] }
    end

    test "a group returning its assigned money matches the row-by-row result (seed #{seed})" do
      assert_equivalent(seed, history: false) { |plan| [ :group, plan.category_groups.find_by!(name: "Outgoing"), nil ] }
    end
  end

  private
    def assert_equivalent(seed, history:)
      runs = [ RowByRowRemoval, CategoryRemoval ].map.with_index do |removal, index|
        plan, headers = travel_to(@base - 1.day) { generate_plan(seed, "#{index}-#{seed}", history: history) }
        kind, target, replacement = yield(plan)
        cursor = plan.reload.server_knowledge
        user_cursor = plan.user.reload.server_knowledge
        report = travel_to(@base) do
          group, category = kind == :group ? [ target, nil ] : [ nil, target ]
          removal.new(group, category, replacement, replacement.nil?, plan.user).call
        end
        plan.reload
        assert_operator plan.server_knowledge, :>, cursor
        assert_operator plan.user.reload.server_knowledge - user_cursor, :>=, plan.server_knowledge - cursor
        snapshot(plan, headers, cursor, report)
      end
      expected, actual = runs
      expected.each_key { |key| assert_equal expected[key], actual[key], "#{key} differs from the row-by-row result" }
    end

    # Two calls with the same seed build the same plan, so rows line up by
    # their order of creation.
    def generate_plan(seed, tag, history:)
      random = Random.new(seed)
      user = User.create!(email_address: "equivalence-#{tag}@example.com", password: "password123")
      session = user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test")
      headers = { "Authorization" => "Bearer #{session.generate_api_token!}" }
      plan = user.budgets.create!(name: "Generated plan")
      cash = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 5_000_000 })
      cards = Array.new(2) { |index| Account.open!(budget: plan, attributes: { "name" => "Card #{index + 1}", "type" => "creditCard", "balance" => 0 }) }
      outgoing = plan.category_groups.create!(name: "Outgoing")
      kept = plan.category_groups.create!(name: "Kept")
      replacement = kept.categories.create!(budget: plan, name: "Replacement")
      other = kept.categories.create!(budget: plan, name: "Other")
      sources = Array.new(random.rand(3..5)) { |index| outgoing.categories.create!(budget: plan, name: "Source #{index + 1}") }
      months = Array.new(random.rand(4..9)) { |index| Date.current.beginning_of_month << index }

      ([ replacement, other ] + sources).each do |category|
        months.select { random.rand < 0.6 }.each do |month|
          amount = [ 0, 12_340, -5_000, 80_000, 1 ].sample(random: random)
          MonthAssignment.set!(budget: plan, category: category, month: month, amount: amount, user: user)
        end
      end
      # A source month that was assigned then cleared collides with an existing
      # replacement row; the replacement row must keep its values/timestamp.
      collision_month = months.first
      MonthAssignment.set!(budget: plan, category: replacement, month: collision_month, amount: 5_000, user: user)
      MonthAssignment.set!(budget: plan, category: sources.first, month: collision_month, amount: 1_000, user: user)
      MonthAssignment.set!(budget: plan, category: sources.first, month: collision_month, amount: 0, user: user)
      if history
        writer = TransactionWriter.new(plan)
        accounts = [ cash, *cards ]
        Transaction.transaction do
          random.rand(25..40).times do
            date = months.sample(random: random) + random.rand(0..27)
            date = Date.current if date > Date.current
            account = accounts.sample(random: random)
            amount = -random.rand(100..90_000)
            if random.rand < 0.2
              lines = [ { "category_id" => sources.sample(random: random).public_id, "amount" => amount / 2 },
                        { "category_id" => [ other, *sources ].sample(random: random).public_id, "amount" => amount - amount / 2 } ]
              writer.persist_new!(writer.build("account_id" => account.public_id, "date" => date.iso8601, "amount" => amount, "subtransactions" => lines))
            else
              category = [ replacement, other, *sources, *sources ].sample(random: random)
              writer.persist_new!(writer.build("account_id" => account.public_id, "date" => date.iso8601, "category_id" => category.public_id, "amount" => amount))
            end
          end
        end
        # Card funding orders same-day rows by public ID, so both plans need
        # the same order.
        plan.transactions.order(:id).each_with_index { |row, index| row.update_columns(public_id: format("%s-transaction-%04d", tag, index)) }
        # Deleted rows keep their category and stamp.
        plan.transactions.order(:id).select { random.rand < 0.1 }.each { |row| row.update_columns(deleted: true) }
        schedules = plan.scheduled_transactions
        attrs = { account: cash, date_first: Date.current.tomorrow, date_next: Date.current.tomorrow, frequency: "monthly", amount: -2_000 }
        random.rand(2..4).times do
          if random.rand < 0.5
            schedules.create!(**attrs, category: sources.sample(random: random), deleted: random.rand < 0.2)
          else
            parent = schedules.create!(**attrs, deleted: random.rand < 0.2)
            parent.scheduled_sub_transactions.create!(category: sources.sample(random: random), amount: -1_000)
            parent.scheduled_sub_transactions.create!(category: [ other, *sources ].sample(random: random), amount: -1_000, deleted: random.rand < 0.3)
          end
        end
      end
      [ plan.reload, headers ]
    end

    def snapshot(plan, headers, cursor, report)
      labels = labels_for(plan)
      result = { report: normalize(report.except(:available_month), labels) }
      result[:month_rows] = MonthCategory.joins(:category).where(categories: { budget_id: plan.id }).order("categories.name", :month)
        .pluck("categories.name", :month, :budgeted, :activity, :credit_activity, :updated_at)
      result[:categories] = plan.categories.order(:id).map { |row| [ row.name, row.deleted, row.knowledge > cursor ] }
      result[:ledger_stamps] = [ plan.transactions, SubTransaction.where(transaction_id: plan.transactions.select(:id)), plan.scheduled_transactions ]
        .map { |scope| scope.order(:id).pluck(:category_id, :knowledge, :updated_at).map { |id, knowledge, time| [ labels[Category.find_by(id: id)&.public_id], [ knowledge - cursor, 0 ].max, time ] } }
      changed = [ plan.transactions, plan.scheduled_transactions, plan.categories, plan.money_movements, plan.money_movement_groups ]
        .flat_map { |scope| scope.where("knowledge > ?", cursor).pluck(:knowledge) }
      assert_equal changed.uniq.size, changed.size, "two changed rows share a knowledge value"
      assert changed.all? { |knowledge| knowledge <= plan.server_knowledge }, "a changed row is ahead of the plan's server knowledge"

      DELTAS.each do |name|
        get "/v1/plans/#{plan.public_id}/#{name}", params: { last_knowledge_of_server: cursor }, headers: headers
        assert_response :ok
        data = response.parsed_body.fetch("data")
        assert_equal plan.server_knowledge, data.fetch("server_knowledge")
        result[:"delta_#{name}"] = normalize(data.except("server_knowledge"), labels)
        get "/v1/plans/#{plan.public_id}/#{name}", params: { last_knowledge_of_server: plan.server_knowledge }, headers: headers
        assert_response :ok
        leftovers = response.parsed_body.fetch("data").except("server_knowledge").values.flatten
        leftovers = leftovers.flat_map { |group| group["categories"] || [ group ] } if name == "categories"
        assert_empty leftovers, "#{name} returned rows again after the deletion's cursor"
      end
      %w[months months/current categories].each do |name|
        get "/v1/plans/#{plan.public_id}/#{name}", headers: headers
        assert_response :ok
        result[:"full_#{name}"] = normalize(response.parsed_body.fetch("data").except("server_knowledge"), labels)
      end
      result
    end

    # Public IDs become "<Model>#<position in the plan>", so the two plans compare.
    def labels_for(plan)
      transactions = plan.transactions
      schedules = plan.scheduled_transactions
      scopes = {
        "Account" => plan.accounts, "CategoryGroup" => plan.category_groups, "Category" => plan.categories, "Payee" => plan.payees,
        "Transaction" => transactions, "SubTransaction" => SubTransaction.where(transaction_id: transactions.select(:id)),
        "ScheduledTransaction" => schedules, "ScheduledSubTransaction" => ScheduledSubTransaction.where(scheduled_transaction_id: schedules.select(:id)),
        "MoneyMovement" => plan.money_movements, "MoneyMovementGroup" => plan.money_movement_groups
      }
      labels = scopes.flat_map { |name, scope| scope.order(:id).pluck(:public_id).each_with_index.map { |id, index| [ id, "#{name}##{index}" ] } }.to_h
      labels[plan.public_id] = "Plan"
      labels[plan.user.public_id] = "User" if plan.user.respond_to?(:public_id)
      labels
    end

    def normalize(value, labels)
      case value
      when Hash then value.to_h { |key, item| [ key.to_s, normalize(item, labels) ] }.reject { |key, _| key.end_with?("_at", "knowledge") }
      when Array then value.map { |item| normalize(item, labels) }
      when String then labels.fetch(value, value)
      else value
      end
    end
end
