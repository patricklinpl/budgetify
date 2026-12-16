require "test_helper"

# #459: payee names are compared with NameCheck.key everywhere, so a name with
# an accented or non-Latin capital finds itself. [engineering] the whole rule
# (case folding, NFC, which of two existing duplicates wins); what YNAB does
# with such names is [unverified]. Synthetic data only.
class Issue459PayeeNamesTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t" }.freeze
  # Accented, Cyrillic and Greek capitals: none is changed by SQLite's LOWER().
  NAMES = [ "Épicerie", "МАГАЗИН", "ΑΓΟΡΑ" ].freeze

  setup do
    Rails.cache.clear
    @user = User.create!(email_address: "names@example.com", password: "password123")
    sign_in_as(@user)
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @budget = PlanLifecycle.create_plan(@user, name: "Names plan")
    @account = Account.open!(budget: @budget, attributes: { "name" => "Checking", "type" => "checking", "balance" => 500_000 })
    @category = @budget.categories.not_deleted.where(internal: false).order(:id).first
  end

  teardown { Rails.cache.clear }

  def register(payee, **extra)
    post users_budget_account_transactions_path(@budget.public_id, @account.public_id),
      params: { transaction: { date: Date.current.iso8601, payee: payee, category_id: "", memo: "", outflow: "5.00", inflow: "" }.merge(extra) }
    assert_response :redirect
  end

  def api_attributes(payee) = { account_id: @account.public_id, date: Date.current.iso8601, amount: -5_000, payee_name: payee }

  def api(body)
    post "/v1/plans/#{@budget.public_id}/transactions", params: body, headers: { "Authorization" => "Bearer #{@token}" }, as: :json
    assert_response :created
  end

  def preview(rows)
    csv = +"Date,Payee,Memo,Outflow,Inflow\n"
    rows.each_with_index { |payee, i| csv << "#{Date.current.iso8601},#{payee},row,#{i + 1}.25,\n" }
    file = Rack::Test::UploadedFile.new(StringIO.new(csv), "text/csv", original_filename: "bank.csv")
    post users_budget_account_import_preview_path(@budget.public_id, @account.public_id), params: { file: file, date_format: "iso" }, headers: TURBO
  end

  def import(rows)
    preview(rows)
    draft = css_select("form.import-confirm input[name=draft]").first["value"]
    digest = css_select("form.import-confirm input[name=digest]").first["value"]
    post users_budget_account_import_confirm_path(@budget.public_id, @account.public_id), params: { draft: draft, digest: digest }, headers: TURBO
  end

  def live_named(name)
    @budget.payees.not_deleted.to_a.select { |p| NameCheck.key(p.name) == NameCheck.key(name) }
  end

  # An already existing duplicate, as older versions of the app left them.
  def duplicate(name)
    payee = @budget.payees.create!(name: "placeholder #{SecureRandom.hex(4)}")
    payee.update_column(:name, name)
    payee
  end

  def add(payee, category: @category)
    writer = TransactionWriter.new(@budget)
    writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601, "amount" => -1_000,
      "payee_id" => payee.public_id, "category_id" => category.public_id, "cleared" => "uncleared"))
  end

  NAMES.each do |name|
    test "two register transactions with payee #{name} use one payee" do
      2.times { register(name) }
      assert_equal 1, live_named(name).size
    end

    test "two single v1 creates with payee #{name} use one payee" do
      2.times { api(transaction: api_attributes(name)) }
      assert_equal 1, live_named(name).size
    end

    test "a v1 bulk create with payee #{name} twice uses one payee" do
      api(transactions: [ api_attributes(name), api_attributes(name) ])
      assert_equal 1, live_named(name).size
    end

    test "an import of two rows with payee #{name} uses one payee" do
      import([ name, name ])
      assert_equal 1, live_named(name).size
    end
  end

  test "upper and lower case spellings find the same payee" do
    payee = @budget.payees.create!(name: "Épicerie")
    api(transactions: [ api_attributes("ÉPICERIE"), api_attributes("épicerie") ])
    assert_equal [ payee.id ], live_named("Épicerie").map(&:id)
  end

  test "names that differ only in accents stay two payees" do
    register("Cafe")
    register("Café")
    assert_equal %w[Cafe Café], @budget.payees.not_deleted.where(name: %w[Cafe Café]).order(:id).pluck(:name)
  end

  test "decomposed and composed spellings are one payee" do
    register("Café".unicode_normalize(:nfd))
    register("Café".unicode_normalize(:nfc))
    assert_equal 1, live_named("Café").size
  end

  test "the duplicate check refuses another case of an accented name" do
    @budget.payees.create!(name: "Épicerie")
    payee = @budget.payees.build(name: "ÉPICERIE")
    assert_not payee.valid?
    assert_equal [ "Name has already been taken" ], payee.errors.full_messages
  end

  test "of two existing duplicates the exact spelling wins, then the lowest id" do
    first = duplicate("Épicerie")
    second = duplicate("ÉPICERIE")
    third = duplicate("ÉPICERIE")
    assert_equal second, @budget.payees.not_deleted.named("ÉPICERIE").first
    assert_equal first, @budget.payees.not_deleted.named("Épicerie").first
    assert_equal first, @budget.payees.not_deleted.named("épicerie").first
    register("ÉPICERIE")
    api(transaction: api_attributes("ÉPICERIE"))
    assert_equal [ second.id, second.id ], @budget.transactions.where(payee_id: [ first.id, second.id, third.id ]).pluck(:payee_id)
  end

  test "either of two existing duplicates can be saved when its name is not changed" do
    first = duplicate("Épicerie")
    second = duplicate("Épicerie")
    assert first.update(hidden: true)
    assert second.update(manual_category_suggestions: false)
    assert second.update(name: "Épicerie")
  end

  test "combining two existing duplicates leaves one, and Undo brings both back" do
    first = duplicate("Épicerie")
    second = duplicate("Épicerie")
    add(first)
    moved = add(second)
    get users_budget_payees_path(@budget.public_id)
    post combine_users_budget_payees_path(@budget.public_id), params: { payee_ids: [ first.public_id, second.public_id ], name: "Épicerie" }, headers: TURBO
    assert_redirected_to users_budget_payees_path(@budget.public_id)
    assert_equal [ first.id ], live_named("Épicerie").map(&:id)
    assert_equal first.id, moved.reload.payee_id

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal [ first.id, second.id ], live_named("Épicerie").map(&:id).sort
    assert_equal second.id, moved.reload.payee_id

    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert_equal [ first.id ], live_named("Épicerie").map(&:id)
  end

  test "combining into another case of an existing accented payee keeps that payee" do
    kept = @budget.payees.create!(name: "Épicerie")
    a = @budget.payees.create!(name: "Market A")
    b = @budget.payees.create!(name: "Market B")
    post combine_users_budget_payees_path(@budget.public_id), params: { payee_ids: [ a.public_id, b.public_id ], name: "ÉPICERIE" }, headers: TURBO
    assert_redirected_to users_budget_payees_path(@budget.public_id)
    assert_equal [ kept.id ], live_named("Épicerie").map(&:id)
  end

  test "Undo of a combine is refused when a new payee took another case of the name" do
    a = @budget.payees.create!(name: "Épicerie")
    b = @budget.payees.create!(name: "Market B")
    get users_budget_payees_path(@budget.public_id)
    post combine_users_budget_payees_path(@budget.public_id), params: { payee_ids: [ a.public_id, b.public_id ], name: "Market" }, headers: TURBO
    @budget.payees.create!(name: "ÉPICERIE")
    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_match(/Nothing was changed: name has already been taken/, flash[:undo_status])
  end

  def combine_two(payees, name)
    get users_budget_payees_path(@budget.public_id)
    post combine_users_budget_payees_path(@budget.public_id), params: { payee_ids: payees.map(&:public_id), name: name }, headers: TURBO
    assert_redirected_to users_budget_payees_path(@budget.public_id)
  end

  def undo_step
    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_match(/Undid combining the payees/, flash[:undo_status])
  end

  def redo_step
    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert_match(/Redid combining the payees/, flash[:undo_status])
  end

  def payee_state = @budget.payees.order(:id).pluck(:id, :name, :deleted)

  [ 3, 4 ].each do |count|
    [ "Épicerie", "Market" ].each do |name|
      how = name == "Épicerie" ? "under the same name" : "with the kept payee renamed"
      test "combining two of #{count} existing duplicates #{how} can be undone, redone and undone again" do
        dups = Array.new(count) { duplicate("Épicerie") }
        rows = dups.map { |payee| add(payee) }
        original = payee_state
        combine_two(dups.first(2), name)
        combined = payee_state
        assert_not_equal original, combined

        undo_step
        assert_equal original, payee_state
        assert_equal dups.map(&:id), rows.map { |row| row.reload.payee_id }
        redo_step
        assert_equal combined, payee_state
        undo_step
        assert_equal original, payee_state
      end
    end
  end

  test "Undo of a combine of duplicates is refused when a new payee took the name after it" do
    dups = Array.new(3) { duplicate("Épicerie") }
    combine_two(dups.first(2), "Market")
    dups.last.update!(name: "Elsewhere")
    @budget.payees.create!(name: "ÉPICERIE")
    before = payee_state

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_match(/Nothing was changed: name has already been taken/, flash[:undo_status])
    assert_equal before, payee_state
  end

  test "Undo of a combine of duplicates is refused when another payee was renamed to the name after it" do
    dups = Array.new(3) { duplicate("Épicerie") }
    other = @budget.payees.create!(name: "Bakery")
    combine_two(dups.first(2), "Market")
    dups.last.update!(name: "Elsewhere")
    other.update!(name: "épicerie")
    before = payee_state

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_match(/Nothing was changed: name has already been taken/, flash[:undo_status])
    assert_equal before, payee_state
  end

  test "a combine step recorded before twins were stored keeps the old behavior" do
    dups = Array.new(3) { duplicate("Épicerie") }
    combine_two(dups.first(2), "Market")
    step = UndoStep.where(kind: "combine_payees").last
    assert_equal [ dups.last.id ], step.before.fetch("twins")
    step.update!(before_json: JSON.generate(step.before.except("twins")))
    before = payee_state

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_match(/Nothing was changed: name has already been taken/, flash[:undo_status])
    assert_equal before, payee_state

    dups.last.update!(name: "Elsewhere")
    undo_step
  end

  test "the category suggestion is offered for Épicerie" do
    add(@budget.payees.create!(name: "Épicerie"))
    get new_users_budget_account_transaction_path(@budget.public_id, @account.public_id)
    assert_select "datalist option[value='Épicerie'][data-category-default='#{@category.public_id}']"
  end

  test "each spelling of an existing duplicate is offered its own category" do
    other = @budget.categories.not_deleted.where(internal: false).order(:id).second
    add(duplicate("Épicerie"))
    add(duplicate("ÉPICERIE"), category: other)
    get new_users_budget_account_transaction_path(@budget.public_id, @account.public_id)
    assert_select "datalist option[value='Épicerie'][data-category-default='#{@category.public_id}'][data-payee-first]"
    assert_select "datalist option[value='ÉPICERIE'][data-category-default='#{other.public_id}']:not([data-payee-first])"
  end

  test "a suggested category is kept on save for another case of Épicerie" do
    payee = @budget.payees.create!(name: "Épicerie")
    add(payee)
    register("ÉPICERIE", category_id: @category.public_id, category_choice: "suggested")
    assert_equal [ [ payee.id, @category.id ] ] * 2, @budget.transactions.not_deleted.where(amount: [ -1_000, -5_000 ]).pluck(:payee_id, :category_id)
  end

  test "the import preview shows the usual category of Épicerie" do
    add(@budget.payees.create!(name: "Épicerie"))
    preview([ "ÉPICERIE" ])
    assert_select "td", text: /#{Regexp.escape(@category.name)}/
  end

  test "an import remembers the payee chosen before for an accented bank text" do
    payee = @budget.payees.create!(name: "Corner Grocer")
    add(payee).update!(import_payee_name_original: "ÉPICERIE DU COIN 7")
    import([ "Épicerie du coin 7" ])
    assert_equal [ payee.id ] * 2, @budget.transactions.not_deleted.where.not(payee_id: nil).where(opening_balance: false).pluck(:payee_id)
  end

  [ "épicerie", "ÉPICERIE", "ÉPICERIE du" ].each do |query|
    test "the register search finds Épicerie du Coin with #{query}" do
      register("Épicerie du Coin")
      register("Bakery")
      get users_budget_account_transactions_path(@budget.public_id, @account.public_id, q: query)
      assert_select "tbody tr td[data-label=Payee]", count: 1, text: /Épicerie du Coin/
    end
  end

  test "the register search finds a category with an accented capital" do
    @category.update!(name: "Équipement")
    add(@budget.payees.create!(name: "Bakery"))
    get users_budget_account_transactions_path(@budget.public_id, @account.public_id, q: "équipe")
    assert_select "tbody tr td[data-label=Payee]", count: 1, text: /Bakery/
  end

  test "a saved view name is unique in any case of an accented letter" do
    @budget.saved_views.create!(name: "Été")
    clash = @budget.saved_views.new(name: "ÉTÉ")
    clash.valid?
    assert_includes clash.errors[:name], SavedView::NAME_TAKEN
  end

  test "a v1 scheduled transaction uses the existing payee for another case of an accented name" do
    payee = @budget.payees.create!(name: "Épicerie")
    post "/v1/plans/#{@budget.public_id}/scheduled_transactions",
      params: { scheduled_transaction: { account_id: @account.public_id, date: (Date.current + 7).iso8601, amount: -5_000, payee_name: "ÉPICERIE" } },
      headers: { "Authorization" => "Bearer #{@token}" }, as: :json
    assert_response :created
    assert_equal [ payee.id ], @budget.scheduled_transactions.pluck(:payee_id)
  end

  test "a scheduled transaction form uses the existing payee for another case of an accented name" do
    payee = @budget.payees.create!(name: "Épicerie")
    post users_budget_account_scheduled_transactions_path(@budget.public_id, @account.public_id),
      params: { scheduled_transaction: { date: (Date.current + 7).iso8601, frequency: "monthly", payee: "ÉPICERIE", category_id: "", memo: "", outflow: "5.00", inflow: "" } }
    assert_response :redirect
    assert_equal [ payee.id ], @budget.scheduled_transactions.pluck(:payee_id)
  end

  test "a fresh start copies scheduled transactions of two existing duplicates" do
    [ duplicate("Épicerie"), duplicate("ÉPICERIE") ].each do |payee|
      @budget.scheduled_transactions.create!(account: @account, payee: payee, amount: -5_000, frequency: "monthly",
        date_first: Date.current + 7, date_next: Date.current + 7)
    end
    copied = PlanLifecycle.create_plan(@user, name: "Copy")
    PlanLifecycle.send(:copy_scheduled_transactions, @budget, copied, { @account.id => copied.accounts.create!(name: "Checking", type: "checking").id }, {})
    assert_equal 1, copied.payees.not_deleted.where(transfer_account_id: nil).to_a.count { |p| NameCheck.key(p.name) == "épicerie" }
  end

  # The ceilings are the counts measured on main (1e8183f) by these same tests.
  MAIN_QUERIES = { single: 31, bulk: 448, import: 2036 }.freeze

  def queries
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name]) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  test "one transaction takes no more queries than on main" do
    @budget.payees.create!(name: "Bakery")
    api(transaction: api_attributes("Bakery"))
    count = queries { api(transaction: api_attributes("BAKERY")) }
    assert_operator count, :<=, MAIN_QUERIES[:single]
  end

  test "a bulk create of 20 takes no more queries than on main" do
    @budget.payees.create!(name: "Bakery")
    api(transaction: api_attributes("Bakery"))
    count = queries { api(transactions: Array.new(20) { api_attributes("BAKERY") }) }
    assert_operator count, :<=, MAIN_QUERIES[:bulk]
  end

  test "an import of 100 rows takes no more queries than on main" do
    @budget.payees.create!(name: "Bakery")
    api(transaction: api_attributes("Bakery"))
    count = queries { import(Array.new(100, "BAKERY")) }
    assert_equal 101, @budget.transactions.not_deleted.where(opening_balance: false).count
    assert_operator count, :<=, MAIN_QUERIES[:import]
  end
end
