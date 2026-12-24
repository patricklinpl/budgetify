require "test_helper"

# #65 FLAG-01 flag menu, Edit Flags, row icons and search. Synthetic data only.
# [reference] = captured 2026-12-05; [engineering] = our choice where the capture is silent.
class RegisterFlagsTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "flags@example.com", password: "password123")
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Flags plan")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    @writer = TransactionWriter.new(@plan)
    @a = put(-10_000, "Corner Shop")
    @b = put(-2_500, "Bakery")
    @c = put(-4_000, "Pharmacy")
  end

  def put(amount, payee, extra = {})
    @writer.persist_new!(@writer.build({ "account_id" => @account.public_id, "date" => Date.current.iso8601, "amount" => amount, "payee_name" => payee, "cleared" => "uncleared" }.merge(extra)))
  end

  def register(params = {}) = get(users_budget_account_transactions_path(@plan.public_id, @account.public_id, params))

  def bulk(operation, rows, extra = {})
    post bulk_users_budget_account_transactions_path(@plan.public_id, @account.public_id), params: { operation: operation, transaction_ids: rows.map(&:public_id) }.merge(extra)
  end

  def edit_flags(names) = patch(users_budget_account_flag_names_path(@plan.public_id, @account.public_id), params: { flag_names: names })

  test "[reference] the Flag menu lists six flags in order with number badges, Edit Flags, and Clear hidden until a flagged row is selected" do
    register
    assert_select "[role=menu][aria-label=Flag] li:not([data-selection-target=clearFlag]) button[name=operation]", 6
    assert_equal %w[Red Orange Yellow Green Blue Purple], css_select("[role=menu][aria-label=Flag] .register-flag-menu__name").map(&:text).first(7).reject { |t| %w[Clear].include?(t) }
    assert_equal %w[0 1 2 3 4 5 6], css_select(".register-flag-menu__key").map(&:text)
    assert_select "li[data-selection-target=clearFlag][hidden] button[value='flag:none']", 1
    assert_select "[role=menuitem].register-flag-menu__edit", text: "Edit Flags"
    assert_select "[role=menuitemradio][aria-checked=false][data-selection-target=flagItem]", 6
  end

  test "[reference] each row checkbox carries its flag so the menu can show the current flag" do
    @b.update!(flag_color: "green")
    register
    assert_select "input[name='transaction_ids[]'][data-flag-color=green][data-flagged=true]", 1
    assert_select "input[name='transaction_ids[]'][data-flagged=false]", 3
  end

  test "[reference] a flagged row shows a filled flag and an unflagged row an outline flag" do
    @b.update!(flag_color: "orange")
    register
    assert_select "td.register-flag-cell svg.register-flag--orange[aria-label=Orange][role=img]", 1
    assert_select "td.register-flag-cell svg.register-flag--none[aria-hidden=true]", 3
    assert_select "td.register-flag-cell svg.register-flag--orange path[fill=currentColor]", 1
    assert_select "td.register-flag-cell svg.register-flag--none path[fill=none]", 3
  end

  test "[reference] applying a flag sets it on exactly the selected rows and changes no amount" do
    before = @account.reload.balance
    bulk("flag:blue", [ @a, @b ])
    assert_equal "2 transactions flagged.", flash[:notice]
    assert_equal [ "blue", "blue", nil ], [ @a, @b, @c ].map { |t| t.reload.flag_color }
    assert_equal [ -10_000, -2_500, -4_000 ], [ @a, @b, @c ].map { |t| t.reload.amount }
    assert_equal before, @account.reload.balance
  end

  test "[reference] Clear removes the flag and amounts stay the same" do
    bulk("flag:green", [ @a ])
    bulk("flag:none", [ @a ])
    assert_equal "1 transaction unflagged.", flash[:notice]
    assert_nil @a.reload.flag_color
    assert_equal(-10_000, @a.amount)
  end

  test "[engineering] bulk flag keeps memo, payee and category, and replaces an existing flag" do
    @a.update!(flag_color: "red", flag_name: "Check this", memo: "keep me")
    bulk("flag:purple", [ @a ])
    @a.reload
    assert_equal [ "purple", nil, "keep me", "Corner Shop" ], [ @a.flag_color, @a.flag_name, @a.memo, @a.payee.name ]
  end

  test "[engineering] a bulk flag is an Undo step and Undo restores the old flag" do
    @a.update!(flag_color: "red")
    bulk("flag:blue", [ @a ])
    assert_equal "blue", @a.reload.flag_color
    post users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "t1" }
    assert_equal "red", @a.reload.flag_color
  end

  test "[engineering] an unknown color, a scheduled row and a missing row change nothing" do
    bulk("flag:pink", [ @a ])
    assert_match(/Choose Memo, Clear, Flag/, flash[:alert])
    assert_nil @a.reload.flag_color
    bulk("flag:red", [ @a, @b ], scheduled_ids: [ "x" ])
    assert_match(/Scheduled transactions/, flash[:alert])
    assert_equal [ nil, nil ], [ @a, @b ].map { |t| t.reload.flag_color }
  end

  def transfer_to(destination)
    @writer.persist_new!(@writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
      "amount" => -1_000, "transfer_account_id" => destination.public_id, "memo" => "Internal move"))
  end

  test "[engineering] cash transfers and ordinary rows flag together, with one Undo and no mirror edit" do
    savings = @plan.accounts.create!(name: "Savings", type: "savings")
    transfer = transfer_to(savings)
    pair = transfer.reload.transfer_transaction
    pair.update!(flag_color: "purple", flag_name: "Keep", approved: false)
    mirror = pair.attributes
    @a.update!(flag_color: "green")
    assert_difference("UndoStep.count", 1) { bulk("flag:orange", [ @a, transfer ]) }
    assert_equal [ "orange", "orange" ], [ @a.reload.flag_color, transfer.reload.flag_color ]
    assert_equal mirror, pair.reload.attributes
    post users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "undo" }
    assert_equal [ "green", nil ], [ @a.reload.flag_color, transfer.reload.flag_color ]
    post users_budget_redo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "redo" }
    assert_equal [ "orange", "orange" ], [ @a.reload.flag_color, transfer.reload.flag_color ]
    post bulk_users_budget_account_transactions_path(@plan.public_id, savings.public_id),
      params: { operation: "flag:none", transaction_ids: [ pair.public_id ] }
    assert_nil pair.reload.flag_color
    assert_nil pair.flag_name
    assert_equal "orange", transfer.reload.flag_color
  end

  test "[engineering] a special or stale transfer refuses the whole batch and other bulk operations stay blocked" do
    transfer = transfer_to(@plan.accounts.create!(name: "Savings", type: "savings"))
    payment = transfer_to(@plan.accounts.create!(name: "Card", type: "creditCard"))
    tracking = transfer_to(@plan.accounts.create!(name: "Asset", type: "otherAsset", on_budget: false))
    pair = transfer.reload.transfer_transaction
    assert_no_difference("UndoStep.count") do
      %w[memo clear categorize duplicate delete move].each do |operation|
        bulk(operation, [ @a, transfer ])
        assert_match(/transfer, payment or loan row.*Nothing was changed/, flash[:alert])
      end
      [ payment, tracking ].each do |invalid|
        bulk("flag:red", [ @a, transfer, invalid ])
        assert_match(/Nothing was changed/, flash[:alert])
        assert_nil invalid.reload.flag_color
      end
      pair.update!(transfer_transaction: nil)
      bulk("flag:red", [ @a, transfer ])
      assert_match(/Nothing was changed/, flash[:alert])
      pair.update!(transfer_transaction: transfer, deleted: true)
      bulk("flag:red", [ @a, transfer ])
      assert_match(/Nothing was changed/, flash[:alert])
    end
    assert_nil @a.reload.flag_color
    assert_nil transfer.reload.flag_color
  end

  test "[engineering] a changed mirror prevents Undo from overwriting either leg or the rest of the group" do
    transfer = transfer_to(@plan.accounts.create!(name: "Savings", type: "savings"))
    bulk("flag:blue", [ @a, transfer ])
    pair = transfer.reload.transfer_transaction
    pair.update!(flag_color: "green")
    post users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "undo" }
    assert_equal UndoHistory::STALE, flash[:undo_status]
    assert_equal [ "blue", "blue", "green" ], [ @a.reload.flag_color, transfer.reload.flag_color, pair.reload.flag_color ]
  end

  test "[engineering] another register or user's id cannot be mixed into a transfer flag" do
    transfer = transfer_to(@plan.accounts.create!(name: "Cash", type: "cash"))
    other = User.create!(email_address: "foreign@example.com", password: "password123")
    plan = PlanLifecycle.create_plan(other, name: "Other")
    account = plan.accounts.create!(name: "Foreign", type: "cash")
    foreign = account.transactions.create!(budget: plan, date: Date.current, amount: 0, cleared: "uncleared")
    [ transfer.reload.transfer_transaction, foreign ].each do |invalid|
      bulk("flag:red", [ transfer, @a, invalid ])
      assert_match(/could not be found/, flash[:alert])
      assert_nil invalid.reload.flag_color
      assert_nil transfer.reload.flag_color
      assert_nil @a.reload.flag_color
    end
    post bulk_users_budget_account_transactions_path(plan.public_id, account.public_id),
      params: { operation: "flag:red", transaction_ids: [ foreign.public_id ] }
    assert_response :not_found
    assert_nil foreign.reload.flag_color
  end

  test "[reference] Edit Flags renames a flag for the plan: the menu, the row label and search use the new name" do
    @a.update!(flag_color: "red")
    edit_flags("red" => "  Check   this ")
    assert_equal "Flag names saved.", flash[:notice]
    assert_equal({ "red" => "Check this" }, @plan.reload.flag_names)
    register
    assert_select "svg.register-flag--red[aria-label='Check this']", 1
    assert_select ".register-flag-menu__name", text: "Check this"
    assert_select "input#flag-name-red[value='Check this']", 1
    assert_select "input#flag-name-orange[placeholder=Orange]", 1
    assert_equal "", css_select("input#flag-name-orange").first["value"].to_s
  end

  test "[reference] clearing a name and pressing Done restores the default" do
    edit_flags("orange" => "Probe")
    edit_flags("orange" => "")
    assert_equal({}, @plan.reload.flag_names)
    register
    assert_select ".register-flag-menu__name", text: "Orange"
  end

  test "[engineering] Edit Flags leaves the names not posted alone, caps the length, and refuses another user's plan" do
    edit_flags("red" => "Keep")
    edit_flags("blue" => "Other")
    assert_equal({ "red" => "Keep", "blue" => "Other" }, @plan.reload.flag_names)
    edit_flags("green" => "x" * (Budget::FLAG_NAME_LIMIT + 1))
    assert_match(/at most #{Budget::FLAG_NAME_LIMIT} characters/, flash[:alert])
    assert_equal({ "red" => "Keep", "blue" => "Other" }, @plan.reload.flag_names)
    edit_flags("bogus" => "Nope")
    assert_equal({ "red" => "Keep", "blue" => "Other" }, @plan.reload.flag_names)

    other = User.create!(email_address: "flags2@example.com", password: "password123")
    other_plan = PlanLifecycle.create_plan(other, name: "Other plan")
    other_account = other_plan.accounts.create!(name: "Checking", type: "checking")
    patch users_budget_account_flag_names_path(other_plan.public_id, other_account.public_id), params: { flag_names: { red: "Hijack" } }
    assert_response :not_found
    assert_equal({}, other_plan.reload.flag_names)
  end

  test "[reference] search matches a flagged row by its flag name and by its color name, and a different color hides it" do
    edit_flags("orange" => "Probe Flag")
    @b.update!(flag_color: "orange")
    register(q: "probe")
    assert_select "td[data-label=Payee]", text: "Bakery"
    assert_select "td[data-label=Payee]", text: "Corner Shop", count: 0
    register(q: "ORANGE")
    assert_select "td[data-label=Payee]", text: "Bakery"
    assert_select "td[data-label=Payee]", count: 1
    register(q: "purple")
    assert_select "td[data-label=Payee]", count: 0
    assert_select ".register-page__hidden", text: /4 transactions hidden by filters/
  end

  test "[engineering] search still matches payees, and an API flag name on a row" do
    @a.update!(flag_color: "red", flag_name: "Review later")
    register(q: "bakery")
    assert_select "td[data-label=Payee]", text: "Bakery", count: 1
    register(q: "review")
    assert_select "td[data-label=Payee]", text: "Corner Shop", count: 1
  end

  test "[engineering] a flag_names value that is a string, an array or nested is refused cleanly, not a 500" do
    edit_flags("red" => "Keep")
    [ "oops", [ "a", "b" ], { "red" => [ "x" ] }, { "red" => { "deep" => "x" } } ].each do |bad|
      patch users_budget_account_flag_names_path(@plan.public_id, @account.public_id), params: { flag_names: bad }
      assert_redirected_to users_budget_account_transactions_path(@plan.public_id, @account.public_id)
      assert_match(/not in the expected form.*Nothing was changed/, flash[:alert])
      assert_equal({ "red" => "Keep" }, @plan.reload.flag_names)
    end
    patch users_budget_account_flag_names_path(@plan.public_id, @account.public_id)
    assert_equal "Flag names saved.", flash[:notice]
    assert_equal({ "red" => "Keep" }, @plan.reload.flag_names)
  end

  test "[engineering] a row's flag label is the plan's custom name, then the API flag_name, then the color name" do
    @a.update!(flag_color: "red", flag_name: "API name")
    @b.update!(flag_color: "red")
    @c.update!(flag_color: "blue", flag_name: "Blue API")
    register
    assert_select "svg.register-flag--red[aria-label='API name']", 1
    assert_select "svg.register-flag--red[aria-label=Red]", 1
    assert_select "svg.register-flag--blue[aria-label='Blue API']", 1
    edit_flags("red" => "Plan name")
    register
    assert_select "svg.register-flag--red[aria-label='Plan name']", 2
    assert_select "svg.register-flag--red[aria-label='API name']", 0
    assert_select "svg.register-flag--blue[aria-label='Blue API']", 1
  end
end
