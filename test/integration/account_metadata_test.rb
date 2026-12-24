require "test_helper"

class AccountMetadataTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = PlanLifecycle.create_plan(@user, name: "Primary")
    @account = checking(@plan, "Everyday")
    @other = checking(@plan, "Reserve")
    @path = users_budget_account_path(@plan.public_id, @account.public_id)
    get "#{@path}/edit"
    @version = version
  end

  test "stale metadata does not touch balances, transfer links, payees or knowledge" do
    writer = TransactionWriter.new(@plan)
    Transaction.transaction do
      writer.persist_new!(writer.build({ "account_id" => @account.public_id, "date" => Date.current.iso8601,
        "amount" => -10_000, "payee_id" => @other.transfer_payee.public_id, "cleared" => "cleared" }))
    end
    # A balance change alone leaves the original editor usable.
    save("Everyday", "Updated")
    assert_response :redirect
    assert_equal "Updated", @account.reload.note
    assert_equal 990_000, @account.balance
    assert_no_changes -> { snapshot } do
      save("Lost", "")
      assert_response :unprocessable_entity
      assert_select "[role=alert] a[href=?]", "#{@path}/edit", text: "Open the current version"
      assert_select "#account_name[value=Lost]"
      save("Everyday", "Updated")
      assert_response :redirect
    end
  end

  test "a validation failure retains the original version through correction" do
    assert_no_changes -> { snapshot } do
      save("Reserve", "Draft")
      assert_response :unprocessable_entity
      assert_select "#account_name-err", /already exists/
      assert_equal @version, version
    end
    @account.update!(note: "Other edit")
    assert_no_changes -> { snapshot } do
      save("Corrected", "Draft")
      assert_response :unprocessable_entity
      assert_select "[role=alert]", /Other edit/
      assert_select "#account_note", "Draft"
    end
  end

  test "the token cannot cross accounts or bypass plan and user scoping" do
    second = PlanLifecycle.create_plan(@user, name: "Second")
    foreign = PlanLifecycle.create_plan(users(:two), name: "Foreign")
    theirs = checking(foreign, "Everyday")
    assert_no_changes -> { snapshot } do
      save("Wrong", "Draft", users_budget_account_path(@plan.public_id, @other.public_id))
      assert_response :unprocessable_entity
      save("Wrong", "Draft", users_budget_account_path(second.public_id, @account.public_id))
      assert_response :not_found
      save("Wrong", "Draft", users_budget_account_path(foreign.public_id, theirs.public_id))
      assert_response :not_found
    end
  end

  %w[close adjust loan_activity loan_payment destroy].each do |action|
    test "refused #{action} allows a fresh edit but guards against later changes" do
      if action.start_with?("loan_")
        post users_budget_accounts_path(@plan.public_id), params: { account: {
          name: "Car", type: "autoLoan", balance: "9750", rate: "6", payment: "300", pair: "none"
        } }
        @account = @plan.accounts.find_by!(name: "Car")
        @path = users_budget_account_path(@plan.public_id, @account.public_id)
      end

      case action
      when "close" then post "#{@path}/close", params: { shown_balance: 999 }
      when "adjust" then post "#{@path}/adjust", params: { adjustment: { balance: "abc" } }
      when "destroy"
        @account.adjust_balance!(900_000)
        delete @path
      else post "#{@path}/#{action}"
      end
      assert_response :unprocessable_entity
      @version = version
      assert_predicate @version, :present?
      save("Renamed", "First")
      assert_response :redirect
      assert_equal [ "Renamed", "First" ], [ @account.reload.name, @account.note ]

      assert_no_changes -> { snapshot } do
        save("Old draft", "Second")
        assert_response :unprocessable_entity
        assert_select "[role=alert]", /Another edit changed/
      end
    end
  end

  private
    def checking(plan, name)
      Account.open!(budget: plan, attributes: { "name" => name, "type" => "checking", "balance" => 1_000_000 })
    end

    def version
      css_select("input[name=metadata_version]").first["value"]
    end

    def save(name, note, path = @path)
      patch path, params: { metadata_version: @version, account: { name: name, note: note } }
    end

    def snapshot
      [ Budget, Account, Transaction, Payee ].map { |model| model.order(:id).map(&:attributes) }
    end
end
