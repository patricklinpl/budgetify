require "application_system_test_case"

class OverspentChipKindSystemTest < ApplicationSystemTestCase
  test "cash and credit chips are distinct and readable in both themes without color alone" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Overspent chip tones")
    group = plan.category_groups.create!(name: "Everyday")
    groceries = group.categories.create!(budget: plan, name: "Groceries test")
    dining = group.categories.create!(budget: plan, name: "Dining test")
    card = Account.open!(budget: plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
    checking = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    writer = TransactionWriter.new(plan)
    spend = ->(account, category) do
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
        "amount" => -5_000, "payee_name" => "Proof store", "category_id" => category.public_id, "cleared" => "uncleared"))
    end
    spend.call(card, groceries)
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_path(plan.public_id)
    credit_colors = assert_chip_states("1 Overspent", "credit", "Credit only", "Credit overspending only")

    spend.call(checking, dining)
    visit users_budget_path(plan.public_id)
    cash_colors = assert_chip_states("2 Overspent", "cash", "Includes cash", "Includes cash overspending")
    assert_equal 2, all("tr.data-table__row .budget-grid__label").size
    assert credit_colors.zip(cash_colors).all? { |yellow, red| yellow != red }
  end

  private
    def assert_chip_states(label, kind, cue, description)
      link = find_link(label, exact: true)
      assert_match(/shell-chip--overspent-#{kind}/, link[:class])
      link.click
      assert_current_path(/filter=overspent/)
      chip = find("a.shell-chip--overspent-#{kind}[aria-current=true]", exact_text: label)
      assert_equal description, find("##{chip['aria-describedby']}", visible: :all).text(:all).strip
      %w[light dark].map do |theme|
        page.execute_script("document.documentElement.setAttribute('data-theme', arguments[0])", theme)
        colors = chip.evaluate_script(<<~JS)
          (function (chip) {
            function rgb(s) { return s.match(/[\\d.]+/g).map(Number); }
            function lum(c) { return c.slice(0,3).map(v => v/255).map(v => v <= 0.04045 ? v/12.92 : ((v+0.055)/1.055)**2.4).reduce((n,v,i) => n + v*[0.2126,0.7152,0.0722][i], 0); }
            const css = getComputedStyle(chip), bg = rgb(css.backgroundColor);
            const [dark, light] = [lum(bg), lum(rgb(css.color))].sort((a,b) => a-b);
            return {bg: bg, contrast: (light+0.05)/(dark+0.05), cue: getComputedStyle(chip.querySelector('.shell-chip__overspent-cue'),'::before').content};
          })(this)
        JS
        assert_equal cue.inspect, colors.fetch("cue")
        assert_equal 1, colors.fetch("bg").fetch(3, 1), "contrast needs an opaque chip background"
        assert_operator colors.fetch("contrast"), :>=, 4.5, "#{kind} chip contrast in #{theme}"
        red, green, blue = colors.fetch("bg")
        if kind == "cash"
          assert_operator red - green, :>, 70, "the cash chip should read as red"
        else
          assert_operator green - blue, :>, 100, "the credit chip should read as yellow"
          assert_operator red, :>=, green
        end
        colors.fetch("bg")
      end
    end
end
