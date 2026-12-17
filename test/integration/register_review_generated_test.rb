require "test_helper"
require_relative "../test_helpers/register_review_helpers"

# #415 A seeded generator of histories that mix imports, typed rows, Match,
# Unmatch, Approve, Reject, Undo and Redo on a checking account and a card.
# After every step the stored balances, category activity and card figures are
# the sums of the live rows (a fresh calculation), and Undo and Redo give back
# exactly the state before and after. A failing seed is named, to be replayed
# with SEEDS=<n>. Synthetic data only.
class RegisterReviewGeneratedTest < ActionDispatch::IntegrationTest
  include RegisterReviewHelpers

  PARTS = 3
  PER_PART = 4
  STEPS = 24
  AMOUNTS = [ -1_500, -2_500, 4_000 ].freeze

  PARTS.times do |part|
    test "generated histories keep every figure equal to a fresh calculation, and Undo and Redo exact (part #{part + 1} of #{PARTS})" do
      # SEEDS=3,7 replays those seeds, dealt out over the parts so each part has some.
      seeds = ENV["SEEDS"] ? ENV["SEEDS"].split(",").map(&:to_i).each_slice(PARTS).filter_map { |group| group[part] } : ((part * PER_PART + 1)..((part + 1) * PER_PART)).to_a
      @recorded = Hash.new(0)
      seeds.each do |seed|
        # Each history starts from the same plan: its writes are rolled back.
        Transaction.transaction(requires_new: true) do
          run_history(seed)
          raise ActiveRecord::Rollback
        end
      end
      assert_operator @recorded.values.sum, :>, 0, "the histories recorded no step" if seeds.size >= PER_PART
    end
  end

  private
    # The rows that matter to a user, and every figure derived from them.
    def view
      current = state
      current.merge(rows: current[:rows].reject { |row| row["deleted"] && row["import_id"].nil? })
    end

    def run_history(seed)
      @rng = Random.new(seed)
      @label = "seed #{seed}"
      @day = 0
      # Rows typed by hand come first: the history is about what happens to them.
      6.times { typed(AMOUNTS.sample(random: @rng), memo: "typed #{@rng.rand(100)}", account: account, date: Date.current - @rng.rand(0..8), category: [ @groceries, @fun, nil ].sample(random: @rng)) }
      trail = [ view ]
      redone = []
      STEPS.times do |step|
        label = "#{@label} step #{step}"
        action = %i[import match match unmatch approve reject undo redo].sample(random: @rng)
        count = UndoStep.where(budget: @plan, undone: false).count
        case action
        when :undo
          next if trail.size == 1

          undo_step
          redone.push(trail.pop)
          assert trail.last == view, "#{label}: Undo gives back the state before"
        when :redo
          next if redone.empty?

          redo_step
          trail.push(redone.pop)
          assert trail.last == view, "#{label}: Redo gives back the state after"
        else
          perform(action)
          next if UndoStep.where(budget: @plan, undone: false).count == count

          @recorded[action] += 1
          trail.push(view)
          redone.clear
        end
        assert_books(label)
      end
    end

    def account = [ @checking, @checking, @card ].sample(random: @rng)

    def perform(action)
      account = self.account
      rows = live(account).reject(&:opening_balance?)
      case action
      when :import
        @day += 1
        amount = AMOUNTS.sample(random: @rng)
        date = (Date.current - @rng.rand(0..8)).iso8601
        outflow, inflow = amount.negative? ? [ format("%.2f", -amount / 1000.0), "" ] : [ "", format("%.2f", amount / 1000.0) ]
        import!("Date,Payee,Memo,Outflow,Inflow\n#{date},Bank #{@day},bank #{@day},#{outflow},#{inflow}\n", account: account)
      when :match
        pairs = rows.select { |r| r.import_id.present? && r.matched_transaction_id.nil? }.product(rows.select { |r| r.import_id.blank? && r.matched_transaction_id.nil? && r.cleared != "reconciled" })
        pair = pairs.select { |bank, hand| bank.amount == hand.amount && (bank.date - hand.date).abs <= CsvImport::MATCH_DAYS }.sample(random: @rng)
        bulk("match", pair, account: account) if pair
      when :unmatch
        matched = rows.select(&:matched_transaction_id).shuffle(random: @rng).first(2)
        bulk("unmatch", matched, account: account) if matched.any?
      when :approve
        bulk("approve", rows.shuffle(random: @rng).first(3), account: account) if rows.any?
      when :reject
        pending = rows.reject(&:approved).shuffle(random: @rng).first(2)
        bulk("reject", pending, account: account) if pending.any?
      end
    end
end
