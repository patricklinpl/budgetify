require "test_helper"

class ManualPayeeDefaultsTest < ActiveSupport::TestCase
  setup do
    @plan = PlanLifecycle.create_plan(users(:one), name: "Payee history")
    @account = @plan.accounts.create!(name: "Checking", type: "checking", balance: 0)
    @other = @plan.accounts.create!(name: "Savings", type: "savings", balance: 0)
    @vacation = @plan.categories.find_by!(name: "Vacation")
    @dining = @plan.categories.find_by!(name: "Dining out")
    @store = @plan.payees.create!(name: "AUD Store")
    @writer = TransactionWriter.new(@plan)
    @defaults = ManualPayeeDefaults.new(@plan)
  end

  test "manual fallback stops at the third row, even with ties in the dates" do
    purchase(@vacation)
    2.times { purchase(nil) }
    assert_equal @vacation.id, default
    purchase(nil)
    assert_nil default
  end

  test "a recent split is not an uncategorized purchase" do
    purchase(@vacation)
    purchase(nil, split: [
      { "amount" => -500, "category_id" => @vacation.public_id },
      { "amount" => -500, "category_id" => @dining.public_id }
    ])
    assert_nil default
  end

  # Engineering regressions only. Mixed histories still need YNAB recordings.
  test "entry still requires account and plan to agree" do
    purchase(@vacation)
    purchase(@dining, account: @other)
    assert_equal @dining.id, @defaults.category_ids[@store.id]
    assert_nil default
    assert_equal @dining.id, @defaults.category_ids(account: @other)[@store.id]
  end

  test "a blank row after conflicting categories does not invent a tie rule" do
    purchase(@vacation)
    purchase(@dining)
    purchase(nil)
    assert_nil default
    assert_nil @defaults.category_ids[@store.id]
  end

  private
    def default
      ids = @defaults.category_ids(account: @account, payee_id: @store.id)
      assert_equal ids, @defaults.category_ids(account: @account).slice(@store.id)
      ids[@store.id]
    end

    def purchase(category, account: @account, split: nil)
      attributes = { "account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => -1_000,
        "category_id" => category&.public_id, "payee_id" => @store.public_id, "cleared" => "uncleared" }
      attributes["subtransactions"] = split if split
      @writer.persist_new!(@writer.build(attributes))
    end
end
