# #65 FLAG-01 [reference, captured 2026-12-05]: a flagged row shows a filled flag
# icon in the flag's color and an unflagged row shows a grey outline flag. The
# icon is decorative or labelled by the caller, so meaning never depends on color.
module RegisterFlagsHelper
  FLAG_PATH = "M3.5 1.75v12.5M3.5 2.5h8.5l-2.25 3 2.25 3H3.5".freeze

  # color is one of Transaction::FLAG_COLORS, or nil for the outline flag.
  def flag_icon(color, label: nil)
    klass = color.present? ? "register-flag register-flag--#{color}" : "register-flag register-flag--none"
    attrs = label ? { role: "img", "aria-label": label } : { "aria-hidden": "true" }
    tag.svg(class: klass, viewBox: "0 0 16 16", width: 16, height: 16, focusable: "false", **attrs) do
      tag.path(d: FLAG_PATH, stroke: "currentColor", "stroke-width": 1.5, "stroke-linecap": "round", "stroke-linejoin": "round", fill: (color.present? ? "currentColor" : "none"))
    end
  end

  # The name a row's flag shows: the plan's custom name, else the name the row
  # carries (API), else the default color name. [engineering] precedence.
  def row_flag_label(budget, row)
    budget.custom_flag_name(row.flag_color) || row.flag_name.presence || budget.flag_label(row.flag_color)
  end
end
