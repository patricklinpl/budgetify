require "application_system_test_case"

# EXPERIMENT BRANCH ONLY - never merged. Reproduction and rate harness for the
# fresh-document input wedge: in 8/8 examined CI reds, the lost input was the
# first real input on a freshly committed document after sign-in.
#
# v1 result (10 runs x 400 iterations, n=3,914 sign-in flows): 2 wedged
# iterations (~0.05% per flow), matching the normal-suite baseline (1/10
# runs). Signature: doc fully loaded, visible, focused, listeners installed,
# CDP input ACKed, zero keydowns heard, no recovery at +1/+3/+8s. Two
# consecutive document births wedged ~22s apart in one browser session that
# was healthy again 15s later: the failure unit is a session-level input
# routing window, not a document. Both wedged sessions showed exactly two
# targets (browser_ui + page, page reporting focus=true).
#
# v2: every input of the iteration is inside rescue-and-count (a wedge on the
# sign-in form fill no longer aborts the run). A caught wedge records the
# wedged doc's role (signin vs landing), the session age parsed from the
# detector error, the browser's target registry (Target.getTargets), and
# long-horizon recovery probes at +20s and +60s to measure window length.
# Probes measure only; nothing is retried or re-sent with intent. Iterations
# and counts print as WEDGE_STRESS lines with the seed for replay.
#
# Control arm: unmodified main (the normal suite signs in once per test; its
# red rate over recent runs is the baseline wedges-per-flow rate).
class InputWedgeStressTest < ApplicationSystemTestCase
  ITERATIONS = ENV.fetch("WEDGE_STRESS_N", "400").to_i

  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Wedge stress plan")
  end

  test "sign-in landing wedge stress" do
    landings = 0
    wedges = 0
    wedges_a = 0
    wedges_b = 0
    ITERATIONS.times do |i|
      begin
        # sessions#create is rate limited per process; the loop clears the
        # per-process throttle counter each iteration.
        Rails.cache.clear
        visit users_sign_in_path
        unless page.has_field?("Email", wait: 3)
          # Sign-out below failed to take; skip rather than retry so the run
          # keeps honest iteration accounting.
          warn "WEDGE_STRESS iteration=#{i} harness=still_signed_in path=#{current_path}"
          next
        end
        fill_in "Email", with: @user.email_address
        fill_in "Password", with: "password"
        click_button "Log in"
        # Let the sign-in POST's redirect commit before the next visit;
        # racing it would send the visit unauthenticated and bounce back.
        unless page.has_no_current_path?(users_sign_in_path, wait: 5)
          warn "WEDGE_STRESS iteration=#{i} harness=post_not_committed path=#{current_path}"
          next
        end
        # Mirror the wedged CI flows: after the sign-in POST lands (root
        # here), the next visit commits the fresh app document that receives
        # the first real input.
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
          raise
        end

        editable = first(:css, "input:not([type='hidden']):not([type='checkbox']):not([type='radio']):not([type='submit']):not([type='button']), textarea", visible: :visible)
        if editable
          begin
            editable.send_keys(:shift)
          rescue InputReadinessGate::NotReady
            wedges_b += 1
            raise
          end
        end
      rescue InputReadinessGate::NotReady => e
        wedges += 1
        role = current_path.start_with?("/users/sign_in") ? "signin" : "landing"
        session_age = e.message[/session age ([\d.]+)s/, 1]
        targets = begin
          infos = page.driver.browser.execute_cdp("Target.getTargets")
          (infos[:targetInfos] || infos["targetInfos"] || []).map { |t| "#{t[:type] || t['type']}:#{(t[:url] || t['url']).to_s.slice(0, 50)}" }.join("|")
        rescue StandardError => cdp_error
          "cdp_error:#{cdp_error.class}"
        end
        # Long-horizon recovery probes: measure how long the routing window
        # lasts. Measurement only; the lost input is never re-sent.
        recovery = []
        horizon = 20
        [ 20, 40 ].each do |delay|
          sleep delay
          begin
            find("body").send_keys(:shift)
            recovery << "+#{horizon}s:heard"
            break
          rescue InputReadinessGate::NotReady
            recovery << "+#{horizon}s:not_heard"
          end
          horizon += delay
        end
        warn "WEDGE_STRESS iteration=#{i} WEDGE role=#{role} session_age=#{session_age} " \
             "targets=#{targets} recovery=#{recovery.join(',')}"
      ensure
        # Sign out without touching the (possibly wedged) page: dropping
        # cookies ends the session for the next iteration. Session rows are
        # test data. SQL relation, not a memoized association.
        page.driver.browser.manage.delete_all_cookies
        Session.where(user: @user).destroy_all
      end
    end
    warn "WEDGE_STRESS_RESULT iterations=#{ITERATIONS} landings=#{landings} wedges=#{wedges} " \
         "wedges_body=#{wedges_a} wedges_editable=#{wedges_b} seed=#{Minitest.seed}"
    assert_operator landings + wedges, :>, 0
  end
end
