# Loads every generated history into Budgetify and compares it with the reference
# model (#418). See README.md in this folder.
#
#   ruby script/ynab_parity/replay.rb
#
# Environment: MAX_EVENTS (1 to 3, default 3), SAMPLE_EVERY (compare every nth
# history, default 1: all), WORKERS (default 4), EXAMPLES (default 5). Exits 1
# if anything differs.
ENV["RAILS_ENV"] = "test"
require "fileutils"
require "json"
require "tmpdir"
require_relative "histories"

module YnabParity
  class Replay
    ROOT = File.expand_path("../..", __dir__)
    TEST_DATABASE = File.join(ROOT, "storage/test.sqlite3")
    TYPES = { cash: "checking", card: "creditCard" }.freeze

    def self.run
      abort "Prepare the test database first: bin/rails db:test:prepare" unless File.exist?(TEST_DATABASE)
      max_events = Integer(ENV.fetch("MAX_EVENTS", 3))
      abort "MAX_EVENTS must be 1, 2 or 3." unless (1..3).cover?(max_events)
      every = Integer(ENV.fetch("SAMPLE_EVERY", 1))
      abort "SAMPLE_EVERY must be 1 or more." unless every >= 1
      histories = Histories.all(max_events: max_events).each_slice(every).map(&:first)
      workers = Integer(ENV.fetch("WORKERS", 4))
      results = Dir.mktmpdir do |dir|
        pids = Array.new(workers) { |number| fork { new(dir, number).compare(histories.each_slice(workers).filter_map { |slice| slice[number] }) } }
        failed = pids.map { |pid| Process.wait2(pid).last }.reject(&:success?)
        abort "#{failed.size} worker(s) stopped with an error, so nothing was compared." if failed.any?
        Array.new(workers) { |number| JSON.parse(File.read(File.join(dir, "#{number}.json"))) }
      end
      report(results.flat_map { |result| result["differences"] }, results.sum { |result| result["checked"] }, histories.size)
    end

    def self.report(differences, checked, expected)
      abort "Only #{checked} of #{expected} histories were compared." unless checked == expected
      puts "#{checked} histories compared, #{differences.size} differ"
      differences.flat_map { |entry| entry["values"].map { |value| value["name"] } }.tally.sort_by { |_, count| -count }.each { |name, count| puts "  #{name}: #{count}" }
      differences.sort_by { |entry| [ entry["label"].count(","), entry["values"].size, entry["label"] ] }.first(Integer(ENV.fetch("EXAMPLES", 5))).each do |entry|
        puts "", entry["label"]
        entry["values"].each { |value| puts format("  %-40s YNAB %9.2f  Budgetify %9.2f", value["name"], value["ynab"] / 1000.0, value["budgetify"] / 1000.0) }
      end
      exit(differences.empty? ? 0 : 1)
    end

    # Each worker uses its own copy of the test database. The copy is deleted at
    # the end, and the original is only read.
    def initialize(dir, number)
      @output = File.join(dir, "#{number}.json")
      database = File.join(dir, "#{number}.sqlite3")
      FileUtils.cp(TEST_DATABASE, database)
      ENV["DATABASE_URL"] = "sqlite3:#{database}"
      require File.join(ROOT, "config/environment")
      require "active_support/testing/time_helpers"
      extend ActiveSupport::Testing::TimeHelpers
    end

    def compare(histories)
      differences = []
      histories.each do |history|
        travel_to(Time.zone.parse("#{Histories::TODAY} 12:00")) do
          ActiveRecord::Base.transaction do
            values = differences_in(history.plan)
            differences << { label: history.label, values: values } if values.any?
            raise ActiveRecord::Rollback
          end
        end
      end
      File.write(@output, JSON.generate(checked: histories.size, differences: differences))
    end

    private
      def differences_in(plan)
        budget, accounts, categories = load_plan(plan)
        Model.new(plan, Histories::MONTHS).results.flat_map do |month, expected|
          date = Date.parse("#{month}-01")
          actual = { "Ready to Assign" => [ expected.ready_to_assign, MonthSerializer.new(budget, date).as_json[:to_be_budgeted] ] }
          expected.categories.each do |id, values|
            json = CategorySerializer.as_json(Category.find(categories.fetch(id).id), month: date)
            actual["#{id} available"] = [ values[:available], json[:balance] ]
            actual["#{id} activity"] = [ values[:activity], json[:activity] ]
          end
          expected.payments.each do |id, values|
            json = CategorySerializer.as_json(Category.find(accounts.fetch(id).payment_category.id), month: date)
            actual["#{id} payment available"] = [ values[:available], json[:balance] ]
          end
          actual.filter_map { |name, (ynab, budgetify)| { name: "#{month} #{name}", ynab: ynab, budgetify: budgetify } if ynab != budgetify }
        end
      end

      def load_plan(plan)
        user = User.create!(email_address: "parity@example.com", password: "password123")
        budget = user.budgets.create!(name: "Parity")
        group = budget.category_groups.create!(name: "Everyday")
        accounts = plan.accounts.to_h { |account| [ account.id, budget.accounts.create!(name: account.id.to_s, type: TYPES.fetch(account.kind)) ] }
        categories = plan.categories.to_h { |id| [ id, group.categories.create!(budget: budget, name: id.to_s) ] }
        categories[:income] = budget.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
        plan.assigned.each do |(id, month), amount|
          categories.fetch(id).month_categories.find_or_initialize_by(month: Date.parse("#{month}-01")).update!(budgeted: amount) unless amount.zero?
        end
        writer = TransactionWriter.new(budget)
        plan.rows.each do |row|
          # The writer creates the other side of a transfer, so write one side.
          next if row.transfer_to && row.amount.positive?

          writer.persist_new!(writer.build({
            "account_id" => accounts.fetch(row.account).public_id, "date" => row.date, "amount" => row.amount,
            "cleared" => "cleared", "approved" => true,
            "category_id" => row.category && categories.fetch(row.category).public_id,
            "transfer_account_id" => row.transfer_to && accounts.fetch(row.transfer_to).public_id
          }.compact))
        end
        [ budget.reload, accounts, categories ]
      end
  end
end

YnabParity::Replay.run if $PROGRAM_NAME == __FILE__
