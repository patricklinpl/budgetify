require "application_system_test_case"

class RegisterRowSelectionSystemTest < ApplicationSystemTestCase
  setup do
    user = users(:one)
    @plan = PlanLifecycle.create_plan(user, name: "Register selection proof")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    writer = TransactionWriter.new(@plan)
    @posted = writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
      "amount" => -12_000, "payee_name" => "Grocer", "cleared" => "uncleared"))
    date = Date.current.tomorrow
    @scheduled = @plan.scheduled_transactions.create!(account: @account, payee: @plan.payees.create!(name: "Subscription"),
      date_first: date, date_next: date, frequency: "weekly", amount: -3_000)
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "REG-03 [engineering] posted and scheduled rows can be selected at a 390px register width" do
    page.driver.browser.manage.window.resize_to(390, 844)
    visit register_path
    assert_equal 390, page.evaluate_script("window.innerWidth")
    posted_box = box("transaction_ids[]", @posted)
    scheduled_box = box("scheduled_ids[]", @scheduled)
    [ posted_box, scheduled_box ].each do |checkbox|
      assert_operator checkbox.native.rect.width, :>, 0
      assert_operator checkbox.native.rect.x + checkbox.native.rect.width, :<=, 390
    end
    before = [ @account.reload.balance, @posted.reload.attributes, @scheduled.reload.attributes ]

    posted_box.click
    assert posted_box.checked?
    assert_selector "[data-selection-target=count]", text: "Selected Total (1)"
    assert_selector "[data-selection-target=totalAmount]", text: "-$12.00"

    scheduled_box.send_keys :space
    assert scheduled_box.checked?
    assert_equal @scheduled.public_id, page.evaluate_script("document.activeElement.value")
    assert_selector "[data-selection-target=count]", text: "2 Transactions"
    assert_no_selector "[data-selection-target=total]"
    assert_equal 0, page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")

    scheduled_box.send_keys :space
    assert_not scheduled_box.checked?
    posted_box.click
    assert_not posted_box.checked?
    assert_no_selector "[data-selection-target=bar]"
    assert_equal before, [ @account.reload.balance, @posted.reload.attributes, @scheduled.reload.attributes ]
  ensure
    page.driver.browser.manage.window.resize_to(*DESKTOP_WINDOW)
  end

  test "REG-03 [engineering] desktop select-all and individual selection still share one bulk bar" do
    visit register_path
    assert_selector "table thead input[aria-label='Select all transactions']"
    all = find("input[data-selection-target=all]")
    all.click
    assert all.checked?
    assert box("transaction_ids[]", @posted).checked?
    assert box("scheduled_ids[]", @scheduled).checked?
    assert_selector "[data-selection-target=count]", text: "3 Transactions"

    box("transaction_ids[]", @posted).click
    assert_not all.checked?
    assert page.evaluate_script("document.querySelector('[data-selection-target=all]').indeterminate")
    assert_selector "[data-selection-target=count]", text: "2 Transactions"
  end

  private
    def register_path = users_budget_account_transactions_path(@plan.public_id, @account.public_id)

    def box(name, row)
      find("input[name='#{name}'][value='#{row.public_id}']", visible: :all)
    end
end
