require "application_system_test_case"

class CategoryGroupMoveSystemTest < ApplicationSystemTestCase
  test "CAT-07 reference unpaid category drops at the destination bottom and stays after reload" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      setup_plan(assigned: 0)
      assert_source_order([ "Dining out", "Entertainment", "Vacation", "Stuff I forgot to plan for" ])
      drag_vacation_to_bottom
      assert_destination_order(needs_names + [ "Vacation" ])
      assert_group_amounts @needs, assigned: "$0.00", activity: "$0.00", available: "$0.00"
      assert_selector ".shell-pill-amount", exact_text: "$1,000.00"
      assert_button "Undo", disabled: false
      visit @path
      assert_destination_order(needs_names + [ "Vacation" ])
      assert_equal @needs.id, @vacation.reload.category_group_id
    end
  end

  test "CAT-07 reference funded drag and Undo preserve the category and restore its original position" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      setup_plan(assigned: 10_000, start_first: true)
      original = category_snapshot
      assert_source_order([ "Vacation", "Dining out", "Entertainment", "Stuff I forgot to plan for" ])
      assert_group_amounts @wants, assigned: "$10.00", activity: "$0.00", available: "$10.00"
      assert_button "Undo", disabled: true
      frame("funded-before")

      drag_vacation_to_bottom
      assert_destination_order(needs_names + [ "Vacation" ])
      assert_source_order([ "Dining out", "Entertainment", "Stuff I forgot to plan for" ])
      assert_group_amounts @needs, assigned: "$10.00", activity: "$0.00", available: "$10.00"
      assert_group_amounts @wants, assigned: "$0.00", activity: "$0.00", available: "$0.00"
      assert_selector ".shell-pill-amount", exact_text: "$990.00"
      assert_equal original, category_snapshot
      frame("funded-after")

      settled_click_button "Undo", exact: true
      assert_text "Undid moving the category."
      assert_source_order([ "Vacation", "Dining out", "Entertainment", "Stuff I forgot to plan for" ])
      assert_destination_order(needs_names)
      assert_group_amounts @wants, assigned: "$10.00", activity: "$0.00", available: "$10.00"
      assert_group_amounts @needs, assigned: "$0.00", activity: "$0.00", available: "$0.00"
      assert_button "Undo", disabled: true
      assert_button "Redo", disabled: false
      visit @path
      assert_source_order([ "Vacation", "Dining out", "Entertainment", "Stuff I forgot to plan for" ])
      assert_selector ".shell-pill-amount", exact_text: "$990.00"
      assert_equal original, category_snapshot
      frame("undo-reload")
      drag_vacation_to_bottom
      visit @path
      assert_destination_order(needs_names + [ "Vacation" ])
      assert_group_amounts @needs, assigned: "$10.00", activity: "$0.00", available: "$10.00"
      assert_group_amounts @wants, assigned: "$0.00", activity: "$0.00", available: "$0.00"
      assert_selector ".shell-pill-amount", exact_text: "$990.00"
      assert_equal original, category_snapshot
      frame("funded-reload")
    end
  end

  test "engineering: keyboard alternative and Redo retain real activity, target and money history" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      setup_plan(assigned: 10_000, activity: true)
      original = category_snapshot
      find("a[aria-label='Move Vacation to another group']").send_keys(:enter)
      assert_selector "h1", exact_text: "Move Vacation to another group"
      select "Needs", from: "Destination group"
      frame("destination-form")
      click_link "Cancel", exact: true
      assert_source_order([ "Dining out", "Entertainment", "Vacation", "Stuff I forgot to plan for" ])
      assert_equal @wants.id, @vacation.reload.category_group_id

      find("a[aria-label='Move Vacation to another group']").send_keys(:enter)
      assert_field "Destination group", with: ""
      select "Needs", from: "Destination group"
      find_button("Move category", exact: true).send_keys(:enter)
      assert_text "Moved Vacation to Needs."
      assert_destination_order(needs_names + [ "Vacation" ])
      assert_group_amounts @needs, assigned: "$10.00", activity: "-$4.00", available: "$6.00"
      assert_group_amounts @wants, assigned: "$0.00", activity: "$0.00", available: "$0.00"
      assert_equal original, category_snapshot

      settled_click_button "Undo", exact: true
      assert_text "Undid moving the category."
      assert_group_amounts @wants, assigned: "$10.00", activity: "-$4.00", available: "$6.00"
      assert_equal original, category_snapshot
      settled_click_button "Redo", exact: true
      assert_text "Redid moving the category."
      visit @path
      assert_destination_order(needs_names + [ "Vacation" ])
      assert_group_amounts @needs, assigned: "$10.00", activity: "-$4.00", available: "$6.00"
      assert_selector ".shell-pill-amount", exact_text: "$990.00"
      assert_equal original, category_snapshot
      frame("activity-redo-reload")
    end
  end

  test "at 390 pixels keyboard Cancel and Move return visible focus to the category link" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      window = page.driver.browser.manage.window
      old_size = window.size
      begin
        window.resize_to(390, 900)
        setup_plan(assigned: 10_000)
        link = "a[aria-label='Move Vacation to another group']"
        assert_no_sideways_scroll
        assert_operator find(link).native.rect.height, :>=, 44
        find(link).send_keys(:enter)
        assert_selector "#destination:focus"
        assert_visible_focus
        assert_no_sideways_scroll
        frame("narrow-form")

        find_link("Cancel", exact: true).send_keys(:enter)
        assert_selector "#{link}:focus"
        assert_visible_focus
        assert_source_order([ "Dining out", "Entertainment", "Vacation", "Stuff I forgot to plan for" ])
        assert_button "Undo", disabled: true
        frame("narrow-cancel")

        find(link).send_keys(:enter)
        assert_selector "#destination:focus"
        select "Needs", from: "Destination group"
        find_button("Move category", exact: true).send_keys(:enter)
        assert_text "Moved Vacation to Needs."
        assert_selector "#{link}:focus"
        assert_visible_focus
        assert_no_sideways_scroll
        assert_destination_order(needs_names + [ "Vacation" ])
        frame("narrow-move")
      ensure
        window.resize_to(old_size.width, old_size.height)
      end
    end
  end

  { "category_to_other_group_back" => 0, "category_with_history_back" => 10_000 }.each do |fixture, amount|
    test "CAT-07 #{fixture} drops at the top across groups" do
      travel_to Time.zone.local(2026, 12, 15, 12) do
        setup_plan(assigned: amount)
        original = category_snapshot
        drag_vacation_to_bottom
        assert_destination_order(needs_names + [ "Vacation" ])
        frame("#{fixture}-start")
        handle = find("#plan-order-#{@vacation.public_id} .plan-order__handle")
        target = find(".budget-grid__label", exact_text: "Entertainment").ancestor("tr")
        page.driver.browser.action.click_and_hold(handle.native).move_to(target.native, 0, -10).release.perform
        assert_text "Moved Vacation to Wants."
        first = [ "Vacation", "Dining out", "Entertainment", "Stuff I forgot to plan for" ]
        assert_source_order(first)
        assert_destination_order(needs_names)
        assert_equal original, category_snapshot
        value = amount.zero? ? "$0.00" : "$10.00"
        assert_group_amounts @wants, assigned: value, activity: "$0.00", available: value
        assert_group_amounts @needs, assigned: "$0.00", activity: "$0.00", available: "$0.00"
        assert_selector ".shell-pill-amount", exact_text: (amount.zero? ? "$1,000.00" : "$990.00")
        frame("#{fixture}-moved")
        settled_click_button "Undo", exact: true
        assert_text "Undid moving the category."
        assert_destination_order(needs_names + [ "Vacation" ])
        assert_equal original, category_snapshot
        frame("#{fixture}-undo")
        settled_click_button "Redo", exact: true
        assert_text "Redid moving the category."
        visit @path
        assert_source_order(first)
        assert_equal original, category_snapshot
        frame("#{fixture}-redo")
      end
    end
  end

  private
    def setup_plan(assigned:, start_first: false, activity: false)
      user = users(:one)
      @plan = PlanLifecycle.create_plan(user, name: "Category move proof")
      @path = users_budget_path(@plan.public_id)
      @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_000_000 })
      @wants = @plan.category_groups.find_by!(name: "Wants")
      @needs = @plan.category_groups.find_by!(name: "Needs")
      @vacation = @wants.categories.find_by!(name: "Vacation")
      @vacation.update!(position: 0) if start_first
      if assigned.positive?
        MonthAssignment.set!(budget: @plan, category: @vacation, month: Date.current.beginning_of_month, amount: assigned, user: user)
      end
      if activity
        @vacation.update!(goal_type: "NEED", goal_target: 25_000, goal_cadence: 1, goal_cadence_frequency: 1, goal_creation_month: Date.current.beginning_of_month)
        writer = TransactionWriter.new(@plan)
        writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601, "amount" => -4_000,
          "category_id" => @vacation.public_id, "payee_name" => "Fixture Merchant", "cleared" => "cleared", "approved" => true))
      end
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit @path
    end

    def drag_vacation_to_bottom
      source = find("#plan-order-#{@vacation.public_id} .plan-order__handle")
      target = find("tr[data-group='#{@needs.public_id}'] .budget-grid__label", exact_text: "Emergency fund").ancestor("tr").find("td[data-label='Assigned']")
      source.drag_to(target)
      assert_text "Moved Vacation to Needs."
    end

    def category_snapshot
      [ @vacation.reload.attributes.except("category_group_id", "position", "knowledge", "updated_at"),
        @vacation.month_categories.order(:id).map(&:attributes), @plan.transactions.order(:id).map(&:attributes),
        @plan.money_movements.order(:id).map(&:attributes), @account.reload.attributes ]
    end

    def needs_names = [ "Groceries", "Transportation", "Health & Personal Care", "Emergency fund" ]
    def assert_source_order(names) = assert_group_order(@wants, names)
    def assert_destination_order(names) = assert_group_order(@needs, names)

    def assert_group_order(group, names)
      assert_selector "tr[data-group='#{group.public_id}']", count: names.size
      assert_equal names, all("tr[data-group='#{group.public_id}'] .budget-grid__label").map(&:text)
    end

    def assert_group_amounts(group, assigned:, activity:, available:)
      within("tr[data-group-id='#{group.public_id}']") do
        { "Assigned" => assigned, "Activity" => activity, "Available" => available }.each do |label, amount|
          assert_selector "td[data-label='#{label}']", exact_text: amount
        end
      end
    end

    def assert_no_sideways_scroll
      assert_equal false, page.evaluate_script("document.documentElement.scrollWidth > document.documentElement.clientWidth")
    end

    def assert_visible_focus
      assert page.evaluate_async_script(<<~JS), "focused control is outside the viewport"
        const done = arguments[0];
        requestAnimationFrame(() => requestAnimationFrame(() => {
          const { top, bottom, left, right } = document.activeElement.getBoundingClientRect();
          done(top >= 0 && bottom <= innerHeight && left >= 0 && right <= innerWidth);
        }));
      JS
    end

    def frame(name)
      save_screenshot(File.join(ENV.fetch("CATEGORY_MOVE_PROOF"), "#{name}.png")) if ENV["CATEGORY_MOVE_PROOF"]
    end
end
