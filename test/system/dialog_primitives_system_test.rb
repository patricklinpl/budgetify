require "application_system_test_case"

# Real-browser behavior of the #71 primitives on the /ui/dialogs preview page.
#
# Labels used in every test name:
#   [reference] behavior named in #71's observed conventions (desktop captures).
#   [engineering] a Budgetify contract with no reference evidence behind it.
# The preview route is not mounted in production, so none of this is proof of a
# production flow. Production dialogs are covered by plan_settings_test (Cancel,
# Fresh Start) and reconciled_row_warning_test (DLG-07 cancel keeps the editor).
class DialogPrimitivesSystemTest < ApplicationSystemTestCase
  setup do
    visit ui_dialogs_path
    assert_selector "[data-controller~=dialog][data-dialog-ready]"
  end

  def open_dialog(label) = click_button(label)

  test "DLG-01 [engineering] Escape closes only the top dialog and the editor keeps its typed text" do
    open_dialog "Editor with warning"
    fill_in "Memo", with: "typed text"
    click_button "Save (reconciled)"
    assert_selector "dialog#dlg-warn[open]"
    page.send_keys :escape
    assert_no_selector "dialog#dlg-warn[open]"
    assert_selector "dialog#dlg-editor[open]"
    assert_equal "typed text", find_field("Memo").value
  end

  test "DLG-01 [engineering] backdrop click closes the dismiss dialog and is ignored by the block dialog" do
    open_dialog "Basic dialog"
    page.execute_script("document.getElementById('dlg-basic').dispatchEvent(new MouseEvent('click', { bubbles: true }))")
    assert_no_selector "dialog#dlg-basic[open]"
    open_dialog "Editor with warning"
    page.execute_script("document.getElementById('dlg-editor').dispatchEvent(new MouseEvent('click', { bubbles: true }))")
    assert_selector "dialog#dlg-editor[open]"
  end

  test "DLG-01 [engineering] Tab and Shift+Tab stay inside the open dialog" do
    open_dialog "Basic dialog"
    inside = "document.activeElement.closest('dialog#dlg-basic') !== null"
    6.times do
      page.send_keys :tab
      assert page.evaluate_script(inside), "Tab left the dialog"
    end
    6.times do
      page.send_keys [ :shift, :tab ]
      assert page.evaluate_script(inside), "Shift+Tab left the dialog"
    end
  end

  test "DLG-02 [engineering] confirm stays disabled until the required choice is made and Cancel leaves the page untouched" do
    open_dialog "Delete with consequences"
    within("dialog#dlg-migrate") do
      assert_selector "li", text: "42 transactions use this category"
      assert_selector "button[data-dialog-confirm][disabled]"
      select "Groceries", from: "Move them to"
      assert_no_selector "button[data-dialog-confirm][disabled]"
      select "Choose a category", from: "Move them to"
      assert_selector "button[data-dialog-confirm][disabled]"
      click_button "Cancel"
    end
    assert_no_selector "dialog[open]"
  end

  test "DLG-03 [reference] inline confirm asks in place, Cancel restores the row, Delete marks it done" do
    counts = -> { [ Budget.count, Account.count, Transaction.count ] }
    before = counts.call
    page.execute_script(<<~JS)
      window.__netCalls = 0;
      const realFetch = window.fetch;
      window.fetch = function(...args) { window.__netCalls += 1; return realFetch.apply(this, args); };
      const realSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function(...args) { window.__netCalls += 1; return realSend.apply(this, args); };
    JS
    within(".inline-confirm") do
      click_button "Delete"
      assert_selector "[role=alert]", text: "Delete this view?"
      click_button "Cancel"
      assert_no_selector "[role=alert]"
      assert_button "Delete"
      assert_no_selector ".inline-confirm--done", visible: :all
      click_button "Delete"
      within("[data-inline-confirm-target=confirm]") { click_button "Delete" }
    end
    assert_selector ".inline-confirm.inline-confirm--done"
    # Preview-only effect: no request is sent and no real data changes.
    assert_equal before, counts.call
    assert_equal 0, page.evaluate_script("window.__netCalls")
  end

  test "DLG-04 [reference] menu closes on Escape and outside click; [engineering] arrows move focus and toggles flip" do
    click_button "View options"
    assert_selector "[role=menu]"
    page.send_keys :arrow_down
    assert_equal "Show hidden categories", page.evaluate_script("document.activeElement.textContent.trim()")
    page.send_keys :end
    assert_equal "Delete view", page.evaluate_script("document.activeElement.textContent.trim()")
    page.send_keys :home
    assert_equal "Show progress bars", page.evaluate_script("document.activeElement.textContent.trim()")
    click_button "Show hidden categories"
    assert_selector "[role=menuitemcheckbox][aria-checked=true]", text: "Show hidden categories"
    page.send_keys :escape
    assert_no_selector "[role=menu]"
    click_button "View options"
    assert_selector "[role=menu]"
    find("h1").click
    assert_no_selector "[role=menu]"
  end

  test "DLG-04 [engineering] Tab exits an open menu from its trigger in either direction" do
    click_button "View options"
    within("[role=menu][aria-label='View options']") do
      assert_selector "button:focus", text: "Show progress bars"
      find("button:focus").send_keys(:tab)
    end
    assert_no_selector "[role=menu][aria-label='View options']"
    assert_selector "button:focus", exact_text: "Reconcile from dock"
    click_button "View options"
    within("[role=menu][aria-label='View options']") do
      find("button:focus").send_keys(:end)
      assert_selector "button:focus", text: "Delete view"
      find("button:focus").send_keys([ :shift, :tab ])
    end
    assert_no_selector "[role=menu][aria-label='View options']"
    assert_selector "button:focus", exact_text: "Long destructive dialog"
    assert_no_selector "dialog[open]"
  end

  test "DLG-05 [reference] wizard Next is gated by the step; [engineering] Back keeps typed values" do
    open_dialog "Wizard"
    within("dialog#dlg-wizard") do
      assert_selector "[data-wizard-target=next][disabled]"
      fill_in "Account name", with: "Checking"
      assert_no_selector "[data-wizard-target=next][disabled]"
      click_button "Next"
      assert_selector ".wizard__progress", text: "Step 2 of 2"
      assert_selector "[data-wizard-target=finish][disabled]"
      fill_in "Current balance", with: "10"
      assert_no_selector "[data-wizard-target=finish][disabled]"
      click_button "Back"
      assert_equal "Checking", find_field("Account name").value
      click_button "Cancel"
    end
    assert_no_selector "dialog[open]"
  end

  test "DLG-06 [reference] the reference panel does not block the page" do
    click_button "Keyboard shortcuts"
    assert_selector "aside#shortcuts", visible: :visible
    assert_selector "button[aria-expanded=true]", text: "Keyboard shortcuts"
    click_button "View options"
    assert_selector "[role=menu]"
    assert_no_selector "dialog[open]"
    assert_selector "aside#shortcuts", visible: :visible
    click_button "Keyboard shortcuts"
    assert_no_selector "aside#shortcuts", visible: :visible
  end

  test "DLG-06 [engineering] Escape hides the panel, sets aria-expanded false and returns focus to the trigger" do
    click_button "Keyboard shortcuts"
    assert_selector "aside#shortcuts", visible: :visible
    page.send_keys :escape
    assert_no_selector "aside#shortcuts", visible: :visible
    assert_selector "button[aria-expanded=false]", text: "Keyboard shortcuts"
    assert page.evaluate_script("document.activeElement === document.querySelector('[data-panel-target=trigger]')"),
      "focus did not return to the trigger"
    assert page.evaluate_script("document.getElementById('shortcuts').hidden")
  end

  test "DLG-08 [engineering] the open error alert exposes its explanation in both themes" do
    [ "light", "dark" ].each do |theme|
      visit ui_dialogs_path(theme: theme)
      assert_selector "html[data-theme=#{theme}] [data-controller~=dialog][data-dialog-ready]"
      open_dialog "Error dialog"
      assert_selector "dialog#dlg-error[open]"
      browser = page.driver.browser
      root = browser.execute_cdp("DOM.getDocument").fetch("root").fetch("nodeId")
      dialog = browser.execute_cdp("DOM.querySelector", nodeId: root, selector: "#dlg-error").fetch("nodeId")
      alert = browser.execute_cdp("Accessibility.getPartialAXTree", nodeId: dialog, fetchRelatives: false).fetch("nodes").first
      assert_equal "alertdialog", alert.dig("role", "value")
      assert_equal "The file could not be read. Try again or pick a different file.", alert.dig("description", "value")
      assert_equal "Could not choose the image", alert.dig("name", "value")
      save_screenshot("dialog-error-description-#{theme}.png") if ENV["ERROR_DIALOG_PROOF"]
      within("dialog#dlg-error") { click_button "OK" }
      assert_no_selector "dialog#dlg-error[open]"
      assert_selector "button[data-dialog-id=dlg-error]:focus"
    end
  end

  # The preview has no retry handler. "Try again" emits dialog:confirm (what a
  # feature would listen for to re-run its action) and OK emits dialog:dismiss;
  # neither calls anything, so no real action is re-invoked here. That is the whole
  # preview contract, and it is what this test pins. A feature owns the real retry.
  test "DLG-08 [engineering] Try again emits the confirm event, OK emits dismiss, neither sends a request" do
    page.execute_script(<<~JS)
      window.__events = [];
      window.__netCalls = 0;
      const realFetch = window.fetch;
      window.fetch = function(...args) { window.__netCalls += 1; return realFetch.apply(this, args); };
      const err = document.getElementById("dlg-error");
      err.addEventListener("dialog:confirm", () => window.__events.push("confirm"));
      err.addEventListener("dialog:dismiss", (e) => window.__events.push("dismiss:" + e.detail.reason));
    JS
    open_dialog "Error dialog"
    within("dialog#dlg-error") { click_button "Try again" }
    assert_no_selector "dialog[open]"
    assert_equal [ "confirm", "dismiss:confirm" ], page.evaluate_script("window.__events")
    open_dialog "Error dialog"
    within("dialog#dlg-error") { click_button "OK" }
    assert_no_selector "dialog[open]"
    assert_equal [ "confirm", "dismiss:confirm", "dismiss:cancel" ], page.evaluate_script("window.__events")
    assert_equal 0, page.evaluate_script("window.__netCalls")
  end

  test "DLG-04 [engineering] menu list is anchored under its trigger" do
    click_button "View options"
    r = page.evaluate_script("(() => { const t = document.querySelector('[data-menu-target=trigger]').getBoundingClientRect(); const l = document.querySelector('[data-menu-target=list]').getBoundingClientRect(); return { dx: Math.abs(l.left - t.left), dy: l.top - t.bottom }; })()")
    assert_operator r["dx"], :<=, 4, "list left is #{r['dx']}px off the trigger"
    assert_operator r["dy"], :>=, -1
    assert_operator r["dy"], :<=, 16, "list sits #{r['dy']}px below the trigger"
  end

  # Observed current behavior, documented here rather than chosen as policy:
  # Tab closes the menu and does not return focus to the trigger.
  test "DLG-04 [engineering, observed] Tab closes the menu without restoring focus to the trigger" do
    click_button "View options"
    page.send_keys :tab
    assert_no_selector "[role=menu]"
    assert_not page.evaluate_script("document.activeElement === document.querySelector('[data-menu-target=trigger]')"),
      "focus was restored to the trigger"
  end

  test "DLG-05 [engineering, observed] Finish checks only the current step, and clearing step 1 blocks Next again" do
    open_dialog "Wizard"
    within("dialog#dlg-wizard") do
      fill_in "Account name", with: "Checking"
      click_button "Next"
      fill_in "Current balance", with: "10"
      click_button "Back"
      fill_in "Account name", with: ""
      assert_selector "[data-wizard-target=next][disabled]"
      click_button "Cancel"
    end
  end

  test "DLG-01 [engineering] the focus trap skips hidden wizard steps (offsetParent filter)" do
    open_dialog "Wizard"
    fill_in "Account name", with: "x"
    8.times do
      page.send_keys :tab
      assert page.evaluate_script("(() => { const a = document.activeElement; return a.closest('dialog#dlg-wizard') !== null && a.offsetParent !== null; })()"),
        "focus reached a hidden or outside element"
    end
  end

  # ---- Overlay geometry and safety (#71 reference acceptance list: long-body
  # wrapping, viewport fit, focus restore, Enter/destructive safety). ----

  def active_text = page.evaluate_script("document.activeElement.textContent.trim()")
  def active_id = page.evaluate_script("document.activeElement.id")

  def with_window(width, height)
    page.driver.browser.manage.window.resize_to(width, height)
    yield
  ensure
    page.driver.browser.manage.window.resize_to(*DESKTOP_WINDOW)
  end

  def rect(selector)
    page.evaluate_script("(() => { const r = document.querySelector(#{selector.to_json}).getBoundingClientRect(); " \
      "return { top: r.top, bottom: r.bottom, left: r.left, right: r.right, height: r.height }; })()")
  end

  def viewport = page.evaluate_script("({ width: document.documentElement.clientWidth, height: window.innerHeight })")

  test "DLG-01 [reference] long content stays in the window: the body scrolls, title and actions stay in view, long names wrap" do
    with_window(1280, 600) do
      open_dialog "Long destructive dialog"
      assert_selector "dialog#dlg-long[open]"
      view = viewport
      dialog = rect("dialog#dlg-long")
      assert_operator dialog["top"], :>=, 0
      assert_operator dialog["bottom"], :<=, view["height"], "the dialog runs past the bottom of the window"
      %w[dialog#dlg-long\ .dialog__title dialog#dlg-long\ .dialog__footer].each do |part|
        r = rect(part.delete("\\"))
        assert_operator r["top"], :>=, dialog["top"] - 1, "#{part} is above the dialog"
        assert_operator r["bottom"], :<=, dialog["bottom"] + 1, "#{part} is cut off below the dialog"
      end
      assert page.evaluate_script("(() => { const b = document.querySelector('#dlg-long .dialog__body'); return b.scrollHeight > b.clientHeight + 10; })()"),
        "the body does not scroll"
      assert page.evaluate_script("(() => { const d = document.getElementById('dlg-long'); return d.scrollWidth <= d.clientWidth; })()"),
        "the long name widened the dialog"
      title = page.evaluate_script("(() => { const t = document.querySelector('#dlg-long .dialog__title'); return { h: t.getBoundingClientRect().height, line: parseFloat(getComputedStyle(t).lineHeight) || 24 }; })()")
      assert_operator title["h"], :>, title["line"] * 1.5, "the long title did not wrap"
      within("dialog#dlg-long") { click_button "Cancel" }
      assert_no_selector "dialog[open]"
    end
  end

  test "DLG-01 [engineering] a destructive dialog with no autofocus and no field opens on Cancel, so Enter dismisses" do
    page.execute_script("window.__events = []; document.addEventListener('dialog:confirm', () => window.__events.push('confirm'))")
    page.execute_script("document.querySelector('#dlg-long .field').remove()")
    open_dialog "Long destructive dialog"
    assert_selector "dialog#dlg-long[open]"
    assert_equal "Cancel", active_text
    page.send_keys :enter
    assert_no_selector "dialog[open]"
    assert_equal [], page.evaluate_script("window.__events")
  end

  test "DLG-07 [engineering] the warning opens on its safe action: Enter cancels the warning and the editor keeps its text" do
    open_dialog "Editor with warning"
    fill_in "Memo", with: "typed text"
    click_button "Save (reconciled)"
    assert_selector "dialog#dlg-warn[open]"
    within("dialog#dlg-warn") { assert_equal "Cancel", active_text }
    page.send_keys :enter
    assert_no_selector "dialog#dlg-warn[open]"
    assert_selector "dialog#dlg-editor[open]"
    assert_equal "typed text", find_field("Memo").value
    assert_equal "Save (reconciled)", active_text
  end

  test "DLG-01 [engineering] Enter in a text field of a destructive dialog does not submit it" do
    page.execute_script("window.__events = []; document.addEventListener('dialog:confirm', () => window.__events.push('confirm'))")
    open_dialog "Long destructive dialog"
    assert_equal "long-note", active_id
    fill_in "Note for the history (optional)", with: "moving to Groceries"
    find_field("Note for the history (optional)").send_keys(:enter)
    assert_selector "dialog#dlg-long[open]"
    assert_equal [], page.evaluate_script("window.__events")
    within("dialog#dlg-long") { click_button "Delete" }
    assert_no_selector "dialog[open]"
    assert_equal [ "confirm" ], page.evaluate_script("window.__events")
  end

  test "DLG-01 [engineering] an explicit autofocus wins over the first field" do
    page.execute_script("document.querySelector('#dlg-long [data-dialog-close]').setAttribute('autofocus', '')")
    open_dialog "Long destructive dialog"
    assert_equal "Cancel", active_text
  end

  test "DLG-07 [engineering] closing a dialog opened from a menu item returns focus to the menu trigger" do
    click_button "Row actions"
    click_button "Open a dialog"
    assert_selector "dialog#dlg-basic[open]"
    page.send_keys :escape
    assert_no_selector "dialog[open]"
    assert_no_selector "[role=menu]"
    assert_equal "Row actions", active_text
  end

  test "DLG-04 [reference] a menu with no room below opens above its trigger and stays in the window" do
    click_button "Row actions"
    assert_selector "[role=menu][aria-label='Row actions']"
    trigger = rect(".dialog-demo__dock [data-menu-target=trigger]")
    list = rect("[role=menu][aria-label='Row actions']")
    assert_operator list["bottom"], :<=, trigger["top"] + 1, "the list is not above its trigger"
    assert_operator trigger["top"] - list["bottom"], :<=, 16, "the list is not anchored to its trigger"
    assert_operator list["top"], :>=, 0
    page.send_keys :escape
    assert_equal "Row actions", active_text
  end

  test "DLG-04 [reference] a menu at the right edge lines up with its trigger's right edge and stays in the window" do
    click_button "More"
    assert_selector "[role=menu][aria-label=More]"
    trigger = page.evaluate_script("(() => { const r = [...document.querySelectorAll('.dialog-demo__dock [data-menu-target=trigger]')][1].getBoundingClientRect(); return { right: r.right, top: r.top }; })()")
    list = rect("[role=menu][aria-label=More]")
    assert_operator list["right"], :<=, viewport["width"], "the list runs past the right edge"
    assert_operator (list["right"] - trigger["right"]).abs, :<=, 4, "the list is not lined up with its trigger"
    assert_operator list["bottom"], :<=, trigger["top"] + 1
  end

  test "DLG-04 [engineering] a menu taller than the room on either side scrolls inside a capped height" do
    with_window(1280, 260) do
      page.execute_script("window.scrollTo(0, 0)")
      list = "[role=menu][aria-label='Row actions']"
      page.execute_script("const l = document.querySelector(#{list.to_json}); for (let i = 0; i < 20; i++) { const li = l.firstElementChild.cloneNode(true); l.appendChild(li) }")
      click_button "Row actions"
      assert_selector list
      r = rect(list)
      assert_operator r["top"], :>=, 0, "the list runs past the top of the window"
      assert page.evaluate_script("(() => { const l = document.querySelector(#{list.to_json}); return l.scrollHeight > l.clientHeight && getComputedStyle(l).overflowY === 'auto'; })()"),
        "the capped list does not scroll"
    end
  end

  test "DLG-04 [engineering] a menu with room below still opens below its trigger" do
    click_button "View options"
    trigger = rect("[data-menu-target=trigger]")
    list = rect("[role=menu][aria-label='View options']")
    assert_operator list["top"], :>=, trigger["bottom"] - 1
    assert_not page.evaluate_script("document.querySelector('[aria-label=\"View options\"]').classList.contains('menu__list--above')")
  end

  # ---- Anchored popover with a pointer (#71 overlay captures: the
  # reconciliation popover and the calendar popup). Popover, menu and modal
  # are distinct primitives. ----

  test "#71 popover [reference] the popover anchors under its trigger with a pointer and overlays the page" do
    layout = -> { [ find("h1").native.location.y, page.evaluate_script("document.querySelector('.ui-preview').scrollHeight") ] }
    before = layout.call
    click_button "Reconcile", exact: true
    assert_selector ".popover__panel[role=dialog]", text: "Is your current balance"
    trigger = rect(".popover:not(.dialog-demo__dock .popover) [data-popover-target=trigger]")
    panel = rect(".popover:not(.dialog-demo__dock .popover) .popover__panel")
    assert_operator panel["top"], :>=, trigger["bottom"], "the panel is not below its trigger"
    assert_operator panel["top"] - trigger["bottom"], :<=, 16, "the panel is not anchored to its trigger"
    arrow = page.evaluate_script("(() => { const p = document.querySelector('.popover:not(.dialog-demo__dock .popover) .popover__panel'); const a = getComputedStyle(p, '::before'); return { content: a.content, left: p.style.getPropertyValue('--popover-arrow') }; })()")
    assert_not_equal "none", arrow["content"], "the pointer is not rendered"
    assert_not_equal "", arrow["left"], "the pointer is not positioned at the trigger"
    assert_equal before, layout.call, "opening the popover moved the page behind it"
    page.send_keys :escape
    assert_no_selector ".popover__panel[role=dialog]", visible: :visible
  end

  test "#71 popover [engineering] opening focus lands inside, Escape closes and restores focus to the trigger" do
    click_button "Reconcile", exact: true
    assert_selector ".popover__panel[role=dialog]"
    assert_equal "How do I find my account balance?", active_text
    assert_selector "[data-popover-target=trigger][aria-expanded=true]", text: "Reconcile"
    page.send_keys :escape
    assert_no_selector ".popover__panel[role=dialog]", visible: :visible
    assert_selector "[data-popover-target=trigger][aria-expanded=false]", text: "Reconcile"
    assert_equal "Reconcile", active_text
  end

  test "#71 popover [engineering] an outside click closes the popover without a side effect" do
    page.execute_script(<<~JS)
      window.__events = [];
      window.__netCalls = 0;
      const realFetch = window.fetch;
      window.fetch = function(...args) { window.__netCalls += 1; return realFetch.apply(this, args); };
      document.addEventListener("popover:choose", (e) => window.__events.push("choose:" + e.detail.choice));
      document.addEventListener("popover:dismiss", (e) => window.__events.push("dismiss:" + e.detail.reason));
    JS
    click_button "Reconcile", exact: true
    assert_selector ".popover__panel[role=dialog]"
    find("h1").click
    assert_no_selector ".popover__panel[role=dialog]", visible: :visible
    click_button "Reconcile", exact: true
    within(".popover:not(.dialog-demo__dock .popover) .popover__panel") { click_button "No" }
    assert_no_selector ".popover__panel[role=dialog]", visible: :visible
    assert_equal [ "dismiss:outside", "choose:no", "dismiss:close" ], page.evaluate_script("window.__events")
    assert_equal 0, page.evaluate_script("window.__netCalls")
    assert_equal "Reconcile", active_text
  end

  test "#71 popover [reference] a popover with no room below flips above its trigger, stays in the window and keeps its pointer" do
    click_button "Reconcile from dock"
    assert_selector ".popover__panel[role=dialog]", text: "$2,468.10"
    trigger = page.evaluate_script("(() => { const r = document.querySelector('.dialog-demo__dock [data-popover-target=trigger]').getBoundingClientRect(); return { left: r.left, top: r.top, cx: r.left + r.width / 2 }; })()")
    panel = rect(".dialog-demo__dock .popover__panel")
    assert_operator panel["bottom"], :<=, trigger["top"] + 1, "the panel is not above its trigger"
    assert_operator trigger["top"] - panel["bottom"], :<=, 16, "the panel is not anchored to its trigger"
    assert_operator panel["top"], :>=, 0, "the panel runs past the top of the window"
    assert_operator panel["left"], :>=, 0, "the panel runs past the left edge"
    arrow = page.evaluate_script("(() => { const p = document.querySelector('.dialog-demo__dock .popover__panel'); const off = parseFloat(p.style.getPropertyValue('--popover-arrow')); const r = p.getBoundingClientRect(); return { x: r.left + off, w: r.width, off: off }; })()")
    assert_operator (arrow["x"] - trigger["cx"]).abs, :<=, 6, "the pointer is not on the trigger"
    assert_operator arrow["off"], :<=, arrow["w"] - 10, "the pointer fell off the panel"
    page.send_keys :escape
    assert_no_selector ".popover__panel[role=dialog]", visible: :visible
  end

  test "#71 popover [engineering] a popover that would run past the right edge lines up with its trigger's right edge" do
    page.execute_script("const w = document.querySelector('.ui-preview > .popover'); w.style.position = 'fixed'; w.style.right = '4px'; w.style.left = 'auto'; w.style.top = '120px'")
    click_button "Reconcile", exact: true
    assert_selector ".popover__panel[role=dialog]", text: "Is your current balance"
    trigger = page.evaluate_script("(() => { const r = document.querySelector('.ui-preview > .popover [data-popover-target=trigger]').getBoundingClientRect(); return { right: r.right, bottom: r.bottom }; })()")
    panel = rect(".ui-preview > .popover .popover__panel")
    assert_operator panel["right"], :<=, viewport["width"], "the panel runs past the right edge"
    assert_operator (panel["right"] - trigger["right"]).abs, :<=, 4, "the panel is not lined up with its trigger's right edge"
    assert_operator panel["top"], :>=, trigger["bottom"] - 1, "the panel did not stay below its trigger"
    page.send_keys :escape
    assert_no_selector ".popover__panel[role=dialog]", visible: :visible
  end

  test "#71 popover [engineering] a popover taller than the room on either side scrolls inside a capped height" do
    with_window(1280, 260) do
      page.execute_script("window.scrollTo(0, 0)")
      page.execute_script("const p = document.querySelector('.dialog-demo__dock .popover__panel'); for (let i = 0; i < 20; i++) { const n = p.firstElementChild.cloneNode(true); p.insertBefore(n, p.querySelector('.popover__actions')) }")
      click_button "Reconcile from dock"
      assert_selector ".popover__panel[role=dialog]", text: "$2,468.10"
      r = rect(".dialog-demo__dock .popover__panel")
      assert_operator r["top"], :>=, 0, "the panel runs past the top of the window"
      assert page.evaluate_script("(() => { const p = document.querySelector('.dialog-demo__dock .popover__panel'); return p.scrollHeight > p.clientHeight && getComputedStyle(p).overflowY === 'auto'; })()"),
        "the capped panel does not scroll"
    end
  end
end
