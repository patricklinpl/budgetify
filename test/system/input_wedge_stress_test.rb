require "application_system_test_case"

# EXPERIMENT BRANCH ONLY - never merged. Reproduction and rate harness for the
# sign-in landing wedge: in 8/8 examined CI reds, the lost input was the first
# real input on the landing document of the test's sign-in form POST (type
# credentials, click "Log in", POST -> 303 -> GET the budget page).
#
# Hypothesis under test: headless Chrome's input routing for a freshly
# committed document can wedge when the navigation was triggered by a trusted
# input still in flight (the form-submit click).
#
# Each iteration signs in through the real form and immediately sends one
# benign Shift to the landing document's body (sub-case A: whole document
# dead) and one to the first visible editable element when present (sub-case
# B: editable/IME path dead). Wedges are counted by the true detector
# signature: InputDeliveryDetector raises InputReadinessGate::NotReady for a
# lost trusted input; the test rescues, counts, abandons the dead document and
# continues. Nothing is retried or re-sent; the detector keeps its 0.2s budget
# and its recovery probes. Iterations and wedge counts print as WEDGE_STRESS
# lines with the seed for replay.
#
# Control arm: unmodified main (the normal suite signs in once per test; its
# red rate over recent runs is the baseline wedges-per-landing rate).
# Run count and n are reported honestly with the results.
class InputWedgeStressTest < ApplicationSystemTestCase
  ITERATIONS = ENV.fetch("WEDGE_STRESS_N", "400").to_i

  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Wedge stress plan")
  end

  test "sign-in landing wedge stress" do
    landings = 0
    wedges_a = 0
    wedges_b = 0
    ITERATIONS.times do |i|
      # sessions#create is rate limited per process; the per-test cache clear
      # in ApplicationSystemTestCase covers one login, the loop clears per
      # iteration.
      Rails.cache.clear
      visit users_sign_in_path
      unless page.has_field?("Email", wait: 3)
        # Sign-out below failed to take; skip rather than retry so the run
        # keeps honest iteration accounting.
        warn "WEDGE_STRESS iteration=#{i} harness=still_signed_in path=#{current_path}"
        page.driver.browser.manage.delete_all_cookies
        Session.where(user: @user).destroy_all
        next
      end
      fill_in "Email", with: @user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      # Let the sign-in POST's redirect commit before the next visit; racing
      # it would send the visit unauthenticated and bounce back to sign-in.
      unless page.has_no_current_path?(users_sign_in_path, wait: 5)
        warn "WEDGE_STRESS iteration=#{i} harness=post_not_committed path=#{current_path}"
        next
      end
      # Mirror the wedged CI flows: after the sign-in POST lands (root here),
      # the next visit commits the fresh app document that receives the first
      # real input.
      visit users_budget_path(@plan.public_id)
      unless page.has_current_path?(%r{/users/budgets/}, wait: 5)
        warn "WEDGE_STRESS iteration=#{i} landing=missed path=#{current_path}"
        next
      end
      landings += 1

      begin
        find("body").send_keys(:shift)
      rescue InputReadinessGate::NotReady
        wedges_a += 1
        warn "WEDGE_STRESS iteration=#{i} subcase=A doc_age=see INPUT_CHECK"
      end

      editable = first(:css, "input:not([type='hidden']):not([type='checkbox']):not([type='radio']):not([type='submit']):not([type='button']), textarea", visible: :visible)
      if editable
        begin
          editable.send_keys(:shift)
        rescue InputReadinessGate::NotReady
          wedges_b += 1
          warn "WEDGE_STRESS iteration=#{i} subcase=B"
        end
      end

      # Sign out without touching the (possibly wedged) page: dropping cookies
      # ends the session for the next iteration. Session rows are test data.
      page.driver.browser.manage.delete_all_cookies
      Session.where(user: @user).destroy_all
    end
    warn "WEDGE_STRESS_RESULT iterations=#{ITERATIONS} landings=#{landings} " \
         "wedges_body=#{wedges_a} wedges_editable=#{wedges_b} seed=#{Minitest.seed}"
  end
end
