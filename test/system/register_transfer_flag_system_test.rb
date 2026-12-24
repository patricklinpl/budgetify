require "application_system_test_case"

class RegisterTransferFlagSystemTest < ApplicationSystemTestCase
  test "[reference] flag, search and clear a posted cash transfer" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Transfer flags")
    plan.update!(flag_names: { "orange" => "TEST Probe Flag" })
    checking, cash = %w[checking cash].map do |type|
      Account.open!(budget: plan, attributes: { "name" => type.capitalize, "type" => type, "balance" => 100_000 })
    end
    writer = TransactionWriter.new(plan)
    transfer = writer.persist_new!(writer.build("account_id" => checking.public_id, "date" => Date.current.iso8601,
      "amount" => -1_000, "transfer_account_id" => cash.public_id, "memo" => "TEST internal transfer"))
    pair = transfer.reload.transfer_transaction
    pair.update!(flag_color: "green")
    # [engineering] The capture did not inspect the counterpart. Preserve it,
    # the reciprocal links and both accounts' cleared and uncleared balances.
    state = lambda do
      [ transfer.reload.attributes.slice(*UndoSnapshot::TX_FIELDS).except("flag_color"),
        pair.reload.attributes.slice(*UndoSnapshot::TX_FIELDS),
        [ checking, cash ].map { |account| account.reload.attributes.values_at("balance", "cleared_balance", "uncleared_balance") } ]
    end
    original = state.call

    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    register = users_budget_account_transactions_path(plan.public_id, checking.public_id)
    visit register
    open_flag_menu
    capture("menu")
    find("[role=menuitemradio][data-flag-color=orange]", text: "TEST Probe Flag").click
    assert_text "1 transaction flagged."
    assert_flagged
    assert_equal original, state.call
    capture("after")
    click_button "Undo"
    assert_text "Undid changing the flags."
    assert_nil transfer.reload.flag_color
    assert_equal original, state.call
    capture("undo")
    click_button "Redo"
    assert_text "Redid changing the flags."
    assert_flagged
    assert_equal original, state.call
    capture("redo")
    page.refresh
    assert_flagged
    capture("reload")

    [ "TEST Probe Flag", "orange", "purple" ].each do |query|
      find("input[name=q]").set(query).send_keys(:enter)
      assert_current_path(/\bq=#{Regexp.escape(CGI.escape(query))}/)
      assert_field "q", with: query
      if query == "purple"
        assert_no_selector "tbody tr", text: "TEST internal transfer"
      else
        assert_flagged
      end
      capture("search-#{query.split.first}")
      visit register
    end
    open_flag_menu
    find('[role=menuitem][value="flag:none"]', text: "Clear").click
    assert_text "1 transaction unflagged."
    capture("clear")
    page.refresh
    assert_selector "tr", text: "TEST internal transfer"
    assert_selector "td.register-flag-cell svg.register-flag--none"
    assert_nil transfer.reload.flag_color
    assert_equal original, state.call
    capture("cleared-reload")
  end

  private
    def open_flag_menu
      find("tr", text: "TEST internal transfer").find("input[data-selection-target=row]").click
      click_button "Flag"
    end

    def assert_flagged
      within(find("tr", text: "TEST internal transfer")) do
        assert_selector 'svg.register-flag--orange[aria-label="TEST Probe Flag"]'
      end
    end

    def capture(name)
      save_screenshot(File.join(ENV["TRANSFER_FLAG_PROOF"], "#{name}.png")) if ENV["TRANSFER_FLAG_PROOF"].present?
    end
end
