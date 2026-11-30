require "application_system_test_case"

# Proof that settled_click addresses the find-then-click race behind the
# lost-input flakes (a re-render detaches or replaces the node between
# Capybara's find and Chrome's dispatch, or an open animation moves the
# coordinates). The end-to-end test replaces the button node inside the
# helper's own animation-frame wait and asserts the live replacement receives
# the click. The no-browser tests pin the retry's exact trigger: only a
# stale-node error is retried, once, with the same locator; anything else
# raises unchanged, so a real regression still fails.
class SettledClickTest < ApplicationSystemTestCase
  test "settled_click clicks the live node when the found node is replaced mid-dispatch" do
    visit users_sign_in_path
    assert_selector "button", text: "Log in"

    page.execute_script(<<~JS)
      window.__clickedBy = null;
      const probe = [...document.querySelectorAll("button")].find((b) => b.textContent.trim() === "Log in");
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
  end

  test "settled_click retries a stale-node error once with the same locator" do
    clicks = []
    fake = Object.new
    define_singleton_method(:find) { |*| fake }
    define_singleton_method(:wait_for_stable_rect) { |*| true }
    define_singleton_method(:diag_click) do |node, name|
      clicks << name
      raise Selenium::WebDriver::Error::UnknownError, "unknown error: unhandled inspector error: {\"code\":-32000,\"message\":\"Node with given id does not belong to the document\"}" if clicks.one?
    end

    settled_click_button "Save"

    assert_equal [ "Save", "Save (retry after stale node)" ], clicks
  end

  test "settled_click retries a StaleElementReferenceError and re-raises any other error" do
    clicks = []
    fake = Object.new
    define_singleton_method(:find) { |*| fake }
    define_singleton_method(:wait_for_stable_rect) { |*| true }
    define_singleton_method(:mark_document_for_click_effect) { true }
    define_singleton_method(:assert_navigation_link!) { |*| true }
    define_singleton_method(:click_took_effect?) { true }
    define_singleton_method(:diag_click) do |node, name|
      clicks << name
      raise Selenium::WebDriver::Error::StaleElementReferenceError, "stale element reference" if clicks.one?
    end

    settled_click_link "Cancel"
    assert_equal [ "Cancel", "Cancel (retry after stale node)" ], clicks

    define_singleton_method(:diag_click) { |*| raise Selenium::WebDriver::Error::UnknownError, "some other inspector error" }
    error = assert_raises(Selenium::WebDriver::Error::UnknownError) { settled_click_button "Save" }
    assert_match(/some other inspector error/, error.message)
  end

  test "settled_click_link retries once when the first click has no effect and not when it does" do
    visit users_sign_in_path
    page.execute_script(<<~JS)
      document.body.insertAdjacentHTML("beforeend", '<a id="probe-link" href="#probe">Probe link</a>');
      window.__probeClicks = 0;
      let swallow = true;
      document.getElementById("probe-link").addEventListener("click", (e) => {
        e.preventDefault();
        window.__probeClicks++;
        if (!swallow) location.hash = "done"; // a visible effect: the URL changes
        swallow = false; // the first click is lost, the retry takes effect
      });
    JS

    settled_click_link "Probe link"

    assert_equal 2, page.evaluate_script("window.__probeClicks")
    assert_match(/#done\z/, page.evaluate_script("location.href"))

    # A click that works the first time is not repeated.
    page.execute_script(<<~JS)
      window.__probeClicks = 0;
      document.getElementById("probe-link").addEventListener("click", () => { location.hash = "again"; });
    JS
    settled_click_link "Probe link"
    assert_equal 1, page.evaluate_script("window.__probeClicks")
  end

  test "settled_click_link raises at the click when the retry also has no effect" do
    visit users_sign_in_path
    page.execute_script(<<~JS)
      document.body.insertAdjacentHTML("beforeend", '<a id="dead-link" href="#probe">Dead link</a>');
      window.__deadClicks = 0;
      document.getElementById("dead-link").addEventListener("click", (e) => { e.preventDefault(); window.__deadClicks++; });
    JS

    error = assert_raises(RuntimeError) { settled_click_link "Dead link" }

    assert_match(/link click had no effect after retry: Dead link/, error.message)
    assert_equal 2, page.evaluate_script("window.__deadClicks")
  end

  test "settled_click_link rejects links with no navigation to observe" do
    visit users_sign_in_path
    page.execute_script(<<~JS)
      document.body.insertAdjacentHTML("beforeend", '<a id="hash-link" href="#">Hash link</a>');
    JS

    assert_raises(ArgumentError) { settled_click_link "Hash link" }
  end

  test "settled_click_button_until retries once when a submit button's first click has no effect, and not when it does" do
    visit users_sign_in_path
    page.execute_script(<<~JS)
      document.body.insertAdjacentHTML("beforeend", '<button type="button" id="probe-button">Probe button</button>');
      window.__buttonClicks = 0;
      document.getElementById("probe-button").addEventListener("click", () => {
        window.__buttonClicks++;
        if (window.__buttonClicks > 1) location.hash = "sent"; // the first click is lost
      });
    JS

    settled_click_button_until "Probe button"
    assert_equal 2, page.evaluate_script("window.__buttonClicks")

    # A button whose first click has an effect is not repeated.
    page.execute_script(<<~JS)
      window.__buttonClicks = 0;
      document.getElementById("probe-button").addEventListener("click", () => { location.hash = "again"; });
    JS
    settled_click_button_until "Probe button"
    assert_equal 1, page.evaluate_script("window.__buttonClicks")
  end

  test "settled_click_button_until with a block uses the block as the outcome and raises when the retry also has none" do
    visit users_sign_in_path
    page.execute_script(<<~JS)
      document.body.insertAdjacentHTML("beforeend", '<button type="button" id="block-button">Block button</button>');
      window.__blockClicks = 0;
      document.getElementById("block-button").addEventListener("click", () => {
        window.__blockClicks++;
        if (window.__blockClicks > 1) document.body.setAttribute("data-done", "1");
      });
    JS
    settled_click_button_until("Block button") { page.has_selector?("body[data-done]", wait: 0) }
    assert_equal 2, page.evaluate_script("window.__blockClicks")

    page.execute_script("document.body.removeAttribute('data-done'); window.__blockClicks = -100;")
    error = assert_raises(RuntimeError) { settled_click_button_until("Block button") { page.has_selector?("body[data-done]", wait: 0) } }
    assert_match(/button click had no effect after retry: Block button/, error.message)
    assert_equal(-98, page.evaluate_script("window.__blockClicks"))
  end

  test "click_took_effect? treats a driver error as no effect" do
    stub_page = Object.new
    stub_page.define_singleton_method(:evaluate_script) { |*| raise Selenium::WebDriver::Error::UnknownError, "boom" }
    define_singleton_method(:page) { stub_page }
    assert_equal false, click_took_effect?
  end
end
