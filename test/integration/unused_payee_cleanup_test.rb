require "test_helper"

class UnusedPayeeCleanupTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Cleanup plan")
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 50_000 })
    @unused = @plan.payees.create!(name: "Unused")
    @path = delete_unused_users_budget_payees_path(@plan.public_id)
    sign_in_as(@user)
  end

  def posted(payee: nil)
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => @cash.public_id, "date" => Date.current.iso8601,
      "amount" => -1_000, "cleared" => "uncleared", "payee_id" => payee&.public_id))
  end

  def schedule(**attrs)
    @plan.scheduled_transactions.create!(account: @cash, date_first: Date.current + 1, date_next: Date.current + 1,
      amount: -1_000, **attrs)
  end

  def guarded_snapshot
    [ @plan.reload.attributes, @cash.reload.attributes, @plan.payees.order(:id).map(&:attributes),
      @plan.transactions.order(:id).map(&:attributes), @plan.scheduled_transactions.order(:id).map(&:attributes) ]
  end

  test "selected unused payees are soft deleted, including hidden and past-only payees; only their v1 delta changes" do
    other = @plan.payees.create!(name: "Another unused", hidden: true)
    used = @plan.payees.create!(name: "Used")
    row = posted(payee: used)
    historical = posted(payee: other)
    historical.update!(deleted: true)
    starting_knowledge = @plan.reload.server_knowledge
    money = @cash.reload.attributes.slice("balance", "cleared_balance", "uncleared_balance")
    snapshot = @plan.transactions.order(:id).map(&:attributes)

    post @path, params: { payee_ids: [ other.public_id, @unused.public_id, other.public_id ] }
    assert_redirected_to users_budget_payees_path(@plan.public_id)
    follow_redirect!
    assert_select "[role=status]", text: "Deleted 2 unused payees."
    assert_select "input[data-name=?]", used.name
    assert_select "input[data-name=?]", other.name, count: 0
    assert @unused.reload.deleted?
    assert other.reload.deleted?
    assert_not used.reload.deleted?
    assert_equal used.id, row.reload.payee_id
    assert_equal snapshot, @plan.transactions.order(:id).map(&:attributes)
    assert_equal money, @cash.reload.attributes.slice(*money.keys)

    token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    get "/v1/plans/#{@plan.public_id}/payees", params: { last_knowledge_of_server: starting_knowledge }, headers: { "Authorization" => "Bearer #{token}" }
    assert_response :success
    data = response.parsed_body.fetch("data")
    assert_equal [ other.public_id, @unused.public_id ].sort, data.fetch("payees").map { |p| p.fetch("id") }.sort
    assert data.fetch("payees").all? { |p| p.fetch("deleted") }
    assert_equal starting_knowledge + 2, data.fetch("server_knowledge")
  end

  test "used posted and scheduled parents and lines, and live locations, make a mixed selection fail atomically" do
    parents = %w[Posted Scheduled].map { |name| @plan.payees.create!(name: name) }
    lines = %w[Posted-line Scheduled-line].map { |name| @plan.payees.create!(name: name) }
    located = @plan.payees.create!(name: "Located")
    located.payee_locations.create!(latitude: "1", longitude: "2")
    posted(payee: parents.first)
    schedule(payee: parents.last)
    posted.sub_transactions.create!(payee: lines.first, amount: -1_000)
    schedule.scheduled_sub_transactions.create!(payee: lines.last, amount: -1_000)
    get users_budget_payees_path(@plan.public_id)
    assert_select "input[data-name=?][data-unused=true]", @unused.name
    (parents + lines + [ located ]).each do |payee|
      assert_select "input[data-name=?][data-unused=false]", payee.name
      assert_no_changes -> { guarded_snapshot } do
        post @path, params: { payee_ids: [ @unused.public_id, payee.public_id ] }
        assert_response :unprocessable_entity
        assert_select "[role=alert]", text: /No payees were deleted/
      end
    end
  end

  test "an out-of-plan, transfer, already deleted or empty selection writes nothing and reveals no other plan" do
    other_plan = PlanLifecycle.create_plan(users(:two), name: "Other plan")
    foreign = other_plan.payees.create!(name: "Private foreign payee")
    transfer = @plan.payees.find_by!(transfer_account_id: @cash.id)
    removed = @plan.payees.create!(name: "Removed", deleted: true)
    [ [ @unused.public_id, foreign.public_id ], [ @unused.public_id, transfer.public_id ],
      [ @unused.public_id, removed.public_id ], [] ].each do |ids|
      assert_no_changes -> { guarded_snapshot } do
        post @path, params: { payee_ids: ids }
        assert_response :unprocessable_entity
        assert_no_match foreign.name, response.body
      end
    end
    post delete_unused_users_budget_payees_path(other_plan.public_id), params: { payee_ids: [ foreign.public_id ] }
    assert_response :not_found
    assert_not foreign.reload.deleted?
  end

  test "Undo refuses a reused name without partially restoring the selection" do
    other = @plan.payees.create!(name: "Other")
    headers = { "X-Turbo-Request-Id" => "cleanup" }
    post @path, params: { payee_ids: [ @unused.public_id, other.public_id ] }, headers: headers
    @plan.payees.create!(name: "OTHER")
    before = guarded_snapshot
    post users_budget_undo_path(@plan.public_id), headers: headers
    assert_match(/name is now in use/, flash[:undo_status])
    assert_equal before, guarded_snapshot
  end

  test "Redo rechecks eligibility and refuses a newly scheduled payee" do
    headers = { "X-Turbo-Request-Id" => "cleanup" }
    post @path, params: { payee_ids: [ @unused.public_id ] }, headers: headers
    post users_budget_undo_path(@plan.public_id), headers: headers
    assert_not @unused.reload.deleted?
    schedule(payee: @unused)
    before = guarded_snapshot
    post users_budget_redo_path(@plan.public_id), headers: headers
    assert_match(/in use/, flash[:undo_status])
    assert_equal before, guarded_snapshot
  end
end
