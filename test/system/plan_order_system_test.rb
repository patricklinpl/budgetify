require "application_system_test_case"

class PlanOrderSystemTest < ApplicationSystemTestCase
  test "CAT-07 reference category and group drops persist, with keyboard reorder and no money changes" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      seed_plan
      visit users_sign_in_path
      fill_in "Email", with: @user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      path = users_budget_path(@plan.public_id)
      visit path
      assert_grid(%w[Bills Needs Wants], [ "Groceries", "Transportation", "Health & Personal Care", "Emergency fund" ])
      assert_selector ".shell-pill-amount", exact_text: "$980.00"
      assert_button "Undo", disabled: true
      frame("before")

      drag(@groceries, @health)
      assert_text "Plan order saved."
      assert_grid(%w[Bills Needs Wants], [ "Transportation", "Groceries", "Health & Personal Care", "Emergency fund" ])
      assert_button "Undo", disabled: true
      frame("category-drag")

      drag(@wants, @bills)
      assert_text "Plan order saved."
      assert_grid(%w[Wants Bills Needs], [ "Transportation", "Groceries", "Health & Personal Care", "Emergency fund" ])
      visit path
      assert_grid(%w[Wants Bills Needs], [ "Transportation", "Groceries", "Health & Personal Care", "Emergency fund" ])
      assert_selector ".shell-pill-amount", exact_text: "$980.00"
      frame("reload")

      # Native submit buttons work without drag; Enter on the focused control
      # moves a sibling by one position rather than crossing a group boundary.
      find("button[aria-label='Move category Groceries up']:enabled").send_keys(:enter)
      assert_text "Plan order saved."
      assert_grid(%w[Wants Bills Needs], [ "Groceries", "Transportation", "Health & Personal Care", "Emergency fund" ])
      assert_selector "[id='plan-order-#{@groceries.public_id}'] button:focus"
      frame("keyboard")
      find("button[aria-label='Move group Bills up']:enabled").send_keys(:enter)
      assert_text "Plan order saved."
      visit path
      assert_grid(%w[Bills Wants Needs], [ "Groceries", "Transportation", "Health & Personal Care", "Emergency fund" ])
      assert_no_selector "[id='plan-order-#{@protected.public_id}']"
      assert_equal @protected_position, @protected.reload.position
      assert_equal @baseline, money_snapshot

      assert_picker new_users_budget_account_transaction_path(@plan.public_id, @cash.public_id), "transaction_category_id", "posted-picker"
      assert_picker new_users_budget_account_scheduled_transaction_path(@plan.public_id, @cash.public_id), "scheduled_transaction_category_id", "schedule-picker"
      visit new_users_budget_account_transaction_path(@plan.public_id, @cash.public_id)
      fill_in "Outflow", with: "5.00"
      select "Split (Multiple Categories)", from: "Category"
      assert_text "Add split transaction"
      assert_picker_order "split_rows_0_category_id"

      visit users_budget_account_transactions_path(@plan.public_id, @cash.public_id)
      find("input[aria-label='Select transaction #{Date.current.iso8601} Fixture Grocer']").click
      click_button "Categorize"
      assert_selector "dialog#dlg-categorize-selected[open]"
      assert_equal [ "Inflow", "Bills", "Wants", "Needs" ], all("#register-categorize-category optgroup").map { |group| group[:label] }
      assert_picker_order "register-categorize-category"
    end
  end

  test "phone-width reorder controls fit and activate without horizontal scroll" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      seed_plan
      window = page.driver.browser.manage.window
      old_size = window.size
      begin
        window.resize_to(390, 900)
        visit users_sign_in_path
        fill_in "Email", with: @user.email_address
        fill_in "Password", with: "password"
        click_button "Log in"
        assert_no_current_path users_sign_in_path
        visit users_budget_path(@plan.public_id)
        control = find("button[aria-label='Move category Groceries down']:enabled")
        assert_no_selector "[id='plan-order-#{@groceries.public_id}'] .plan-order__handle"
        assert_equal false, page.evaluate_script("document.documentElement.scrollWidth > document.documentElement.clientWidth")
        assert_operator control.native.rect.width, :>=, 44
        assert_operator control.native.rect.height, :>=, 44
        row = control.ancestor("tr")
        links = row.find(".budget-grid__actions").native.rect
        assert_operator control.native.rect.y, :>=, links.y + links.height
        control.click
        assert_text "Plan order saved."
        assert_grid(%w[Bills Needs Wants], [ "Transportation", "Groceries", "Health & Personal Care", "Emergency fund" ])
        assert_selector "[id='plan-order-#{@groceries.public_id}'] button:focus"

        # Exercise native keyboard activation after the pointer move. DOM
        # focus alone is not enough: Turbo may scroll back to the top after
        # a successful navigation, hiding the control on a small screen.
        find("button[aria-label='Move category Groceries up']:enabled").send_keys(:enter)
        assert_grid(%w[Bills Needs Wants], [ "Groceries", "Transportation", "Health & Personal Care", "Emergency fund" ])
        assert_selector "[id='plan-order-#{@groceries.public_id}'] button:focus"
        in_viewport = page.evaluate_async_script(<<~JS)
          const done = arguments[0];
          requestAnimationFrame(() => requestAnimationFrame(() => {
            const { top, bottom, left, right } = document.activeElement.getBoundingClientRect();
            done(top >= 0 && bottom <= innerHeight && left >= 0 && right <= innerWidth);
          }));
        JS
        frame("narrow-keyboard")
        assert in_viewport, "restored keyboard focus is outside the viewport"
      ensure
        window.resize_to(old_size.width, old_size.height)
      end
    end
  end

  private
    def seed_plan
      @user = users(:one)
      @plan = PlanLifecycle.create_plan(@user, name: "Plan ordering proof")
      @cash = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_000_000 })
      Account.open!(budget: @plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
      @protected = @plan.category_groups.find_by!(name: Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME)
      @protected.update_columns(position: 0)
      @protected_position = @protected.position
      @bills, @needs, @wants = %w[Bills Needs Wants].map { |name| @plan.category_groups.find_by!(name: name) }
      @groceries = @needs.categories.find_by!(name: "Groceries")
      @health = @needs.categories.find_by!(name: "Health & Personal Care")
      @groceries.month_category_for(Date.current.beginning_of_month).update!(budgeted: 20_000)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build("account_id" => @cash.public_id, "date" => Date.current.iso8601, "amount" => -5_000,
        "category_id" => @groceries.public_id, "payee_name" => "Fixture Grocer", "cleared" => "cleared", "approved" => true))
      @baseline = money_snapshot
    end

    def money_snapshot
      [ @plan.categories.order(:id).pluck(:id, :category_group_id, :goal_type, :goal_target),
        MonthCategory.joins(:category).where(categories: { budget_id: @plan.id }).order(:id).map(&:attributes),
        @plan.transactions.order(:id).map(&:attributes), @plan.accounts.order(:id).map(&:attributes),
        PlanExport.new(@plan).register_csv, @plan.reload.server_knowledge ]
    end

    def assert_grid(groups, categories)
      assert_selector "tr.data-table__group", count: 4
      ([ "Credit Card Payments" ] + groups).each_with_index do |name, index|
        assert_selector :xpath, "(//tr[@data-group-id])[#{index + 1}]//button[@aria-label='Toggle group #{name}']"
      end
      categories.each_with_index do |name, index|
        assert_selector :xpath, "(//tr[@data-group='#{@needs.public_id}'])[#{index + 1}]//span[contains(@class,'budget-grid__label')]", exact_text: name
      end
      grocery = find(".budget-grid__label", exact_text: "Groceries").ancestor("tr")
      within(grocery) do
        assert_selector "td[data-label=Assigned] input[value='20.00']", visible: :all
        assert_selector "td[data-label=Activity]", exact_text: "-$5.00"
        assert_selector "td[data-label=Available]", text: "$15.00"
      end
    end

    def drag(source, target)
      from = find("[id='plan-order-#{source.public_id}'] .plan-order__handle")
      to = find("[id='plan-order-#{target.public_id}']").ancestor("tr").find("td[data-label='Assigned']")
      from.drag_to(to)
    end

    def assert_picker(path, id, name)
      visit path
      assert_picker_order id
      frame(name)
    end

    def assert_picker_order(id)
      select = find("##{id}")
      names = select.all("option", visible: :all).map(&:text).select { |text| [ "Rent/Mortgage", "Dining out", "Groceries", "Transportation" ].include?(text) }
      assert_equal [ "Rent/Mortgage", "Dining out", "Groceries", "Transportation" ], names
    end

    def frame(name)
      save_screenshot(File.join(ENV.fetch("PLAN_ORDER_PROOF"), "#{name}.png")) if ENV["PLAN_ORDER_PROOF"]
    end
end
