require "application_system_test_case"

# Proof that settled_click addresses the find-then-click race behind the
# lost-input flakes (a re-render detaches the node between Capybara's find and
# Chrome's dispatch). The page replaces the button node inside the helper's
# animation-frame wait, so the first click hits a detached node; the retry
# must re-find the live replacement and click it. The assertions are on the
# replacement's own click handler AND on the retry's click-trace entry, so a
# pass proves the retry ran instead of the race simply not occurring.
class SettledClickTest < ApplicationSystemTestCase
  test "settled_click re-finds and clicks the live node when the found node is replaced mid-dispatch" do
    visit users_sign_in_path
    assert_selector "button", text: "Log in"

    page.execute_script(<<~JS)
      window.__clickedBy = null;
      const probe = document.querySelector("button[data-settled-probe]") ||
        [...document.querySelectorAll("button")].find((b) => b.textContent.trim() === "Log in");
      probe.setAttribute("data-settled-probe", "1");
      const armed = { once: true };
      const orig = window.requestAnimationFrame.bind(window);
      window.requestAnimationFrame = (cb) => orig((t) => {
        if (armed.once) {
          armed.once = false;
          const old = document.querySelector("button[data-settled-probe]");
          const clone = old.cloneNode(true);
          clone.addEventListener("click", () => { window.__clickedBy = "replacement"; });
          old.replaceWith(clone);
        }
        cb(t);
      });
    JS

    settled_click_button "Log in"

    assert_equal "replacement", page.evaluate_script("window.__clickedBy")
    assert @click_trace.any? { |entry| entry[:name].to_s.include?("retry after stale node") }, (@click_trace || []).inspect
  end
end
