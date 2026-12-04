require "test_helper"

# #66 LOAN-08 Slice F: the four remaining YNAB loan subtypes (Student Loan,
# Personal Loan, Medical Debt, Other Debt) behave like the existing Auto
# Loan / Mortgage types through creation, the Edit Account dialog, pairing
# and deletion. [reference, captured 2026-12-01] unless tagged otherwise.
class LoanSubtypesTest < ActionDispatch::IntegrationTest
  SUBTYPES = {
    "studentLoan" => "Student Loan",
    "personalLoan" => "Personal Loan",
    "medicalDebt" => "Medical Debt",
    "otherDebt" => "Other Debt"
  }.freeze

  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    @group = @plan.category_groups.create!(name: "Wants")
    @cat = @group.categories.create!(budget: @plan, name: "Loan Cat")
  end

  teardown { Rails.cache.clear }

  SUBTYPES.each do |value, label|
    test "creating a #{label} stores a positive amount owed as debt [reference]" do
      assert_difference -> { @plan.accounts.count }, 1 do
        post "#{@base}/accounts", params: { account: { name: label, type: value, balance: "5000", rate: "5.25", payment: "150" } }
      end
      account = @plan.accounts.find_by!(name: label)
      assert_equal value, account.type
      assert account.loan?
      assert_equal(-5_000_000, account.balance)
      assert_equal BigDecimal("5.25"), account.interest_rate
      assert_equal 150_000, account.minimum_payment
      assert_equal 1, account.transactions.count
      follow_redirect!
      assert_select ".app-shell-account--selected", /#{label}/
    end
  end

  test "every subtype lights up the loan sections on the account page [reference]" do
    SUBTYPES.each_key do |value|
      loan = @plan.accounts.create!(name: "L #{value}", type: value, interest_rate: 5, minimum_payment: 100_000)
      loan.transactions.create!(budget: @plan, date: Date.current, amount: -1_000_000, cleared: "cleared", approved: true).apply_amounts!(+1)
      get "#{@base}/accounts/#{loan.public_id}/edit"
      assert_response :ok, value
      assert_select "select#account_type option[value=#{value}][selected]"
      assert_select "#account_rate"
      assert_select "#account_payment"
      # [reference, captured 2026-12-01] escrow is a mortgage-only question:
      # the field sits in the DOM so an in-dialog switch to Mortgage can
      # reveal it, but stays hidden and disabled for every other subtype.
      if value == "mortgage"
        assert_select "#account_escrow:not([disabled])", { count: 1 }, value
      else
        assert_select "div[data-escrow-gate-target=escrow][hidden] #account_escrow[disabled]", { count: 1 }, value
      end
    end
  end

  test "a zero percent rate is accepted [reference, captured 2026-12-01]" do
    post "#{@base}/accounts", params: { account: { name: "Free", type: "studentLoan", balance: "1000", rate: "0", payment: "50" } }
    assert_redirected_to %r{#{@base}}
    assert_equal BigDecimal("0"), @plan.accounts.find_by!(name: "Free").interest_rate
  end

  test "pairing an existing category at creation creates no target [reference]" do
    post "#{@base}/accounts", params: { account: { name: "Stu", type: "studentLoan", balance: "2000", rate: "4", payment: "100", pair: "existing", pair_category: @cat.public_id } }
    loan = @plan.accounts.find_by!(name: "Stu")
    assert_equal @cat.id, loan.paired_category_id
    assert_not MonthlyTarget.debt?(@cat.reload), "no debt target is created"
  end

  test "unpair and re-pair from the Edit Account dialog [reference]" do
    post "#{@base}/accounts", params: { account: { name: "Stu", type: "studentLoan", balance: "2000", rate: "4", payment: "100", pair: "existing", pair_category: @cat.public_id } }
    loan = @plan.accounts.find_by!(name: "Stu")
    patch "#{@base}/accounts/#{loan.public_id}", params: { account: { name: "Stu", type: "studentLoan", rate: "4", payment: "100", pair_category: "" } }
    assert_redirected_to %r{#{@base}}
    assert_nil loan.reload.paired_category_id
    patch "#{@base}/accounts/#{loan.public_id}", params: { account: { name: "Stu", type: "studentLoan", rate: "4", payment: "100", pair_category: @cat.public_id } }
    assert_equal @cat.id, loan.reload.paired_category_id
  end

  test "Edit Account lists all six subtypes in YNAB order with the current one selected [reference]" do
    loan = @plan.accounts.create!(name: "Med", type: "medicalDebt", interest_rate: 3, minimum_payment: 50_000)
    get "#{@base}/accounts/#{loan.public_id}/edit"
    assert_response :ok
    order = css_select("select#account_type option").map { |o| [ o.text, o["value"], o["selected"] ] }
    assert_equal [
      [ "Mortgage", "mortgage", nil ], [ "Auto Loan", "autoLoan", nil ],
      [ "Student Loan", "studentLoan", nil ], [ "Personal Loan", "personalLoan", nil ],
      [ "Medical Debt", "medicalDebt", "" ], [ "Other Debt", "otherDebt", nil ]
    ], order
  end

  test "switching the subtype is relabel-only [engineering]" do
    loan = @plan.accounts.create!(name: "Car", type: "autoLoan", interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
    loan.transactions.create!(budget: @plan, date: Date.current, amount: -9_750_000, cleared: "cleared", approved: true).apply_amounts!(+1)
    patch "#{@base}/accounts/#{loan.public_id}", params: { account: { name: "Car", type: "studentLoan", rate: "6", payment: "300", pair_category: @cat.public_id } }
    assert_redirected_to %r{#{@base}}
    loan.reload
    assert_equal "studentLoan", loan.type
    assert_equal BigDecimal("6"), loan.interest_rate
    assert_equal 300_000, loan.minimum_payment
    assert_equal @cat.id, loan.paired_category_id
    assert_equal(-9_750_000, loan.balance)
  end

  test "a bogus subtype is refused loudly on edit" do
    loan = @plan.accounts.create!(name: "Car", type: "autoLoan", interest_rate: 6, minimum_payment: 300_000)
    patch "#{@base}/accounts/#{loan.public_id}", params: { account: { name: "Car", type: "yacht", rate: "6", payment: "300" } }
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors", /Choose a loan type/
    assert_equal "autoLoan", loan.reload.type
  end

  test "deleting a paired loan leaves the category [reference, captured 2026-12-01]" do
    post "#{@base}/accounts", params: { account: { name: "Stu", type: "studentLoan", balance: "2000", rate: "4", payment: "100", pair: "existing", pair_category: @cat.public_id } }
    loan = @plan.accounts.find_by!(name: "Stu")
    assert loan.deletable?
    assert_difference -> { @plan.categories.not_deleted.count }, 0 do
      delete "#{@base}/accounts/#{loan.public_id}"
    end
    assert loan.reload.deleted
    assert_not @cat.reload.deleted
  end
end
