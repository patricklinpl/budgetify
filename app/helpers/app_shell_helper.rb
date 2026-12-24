module AppShellHelper
  SHELL_ACCOUNT_GROUPS = [
    [ "CASH", %w[checking savings cash] ],
    [ "CREDIT", %w[creditCard lineOfCredit] ],
    [ "LOANS", %w[mortgage autoLoan studentLoan personalLoan medicalDebt otherDebt] ],
    [ "TRACKING", %w[otherAsset otherLiability] ]
  ].freeze

  # Sidebar groups for a plan: open accounts only, empty groups omitted,
  # each with its subtotal (milliunits). Unmapped types are not shown.
  def shell_account_groups(budget)
    accounts = budget.accounts.not_deleted.where(closed: false).order(:name).to_a
    groups = SHELL_ACCOUNT_GROUPS.filter_map do |label, types|
      members = accounts.select { |account| types.include?(account.type) }
      next if members.empty?

      { label: label, accounts: members, total: members.sum(&:balance) }
    end
    stars = accounts.select { |account| account.starred? && account.star_shortcut_available? }
    groups.unshift(label: "STARRED", accounts: stars, total: stars.sum(&:balance), shortcut: true) if stars.any?
    groups
  end

  # Closed accounts stay reachable as real links (issue #55); they are
  # listed apart from the open groups and carry no balance total.
  def shell_closed_accounts(budget)
    budget.accounts.not_deleted.where(closed: true).order(:name).to_a
  end

  # Account balances are stored in milliunits. Display format is a placeholder
  # until plan currency settings land (#54 PLAN-03).
  def shell_money(milliunits)
    number_to_currency(milliunits / 1000.0)
  end

  # Plans offered in the sidebar plan menu (#54 PLAN-01, PLAN-CANCEL-01):
  # the current plan plus the owner's other plans, by name, at most
  # PLAN_MENU_LIMIT. [engineering] The cap keeps the menu short; View All
  # Plans lists every plan. Only the plan owner's own plans are listed.
  PLAN_MENU_LIMIT = 8

  # Returns [plans, count of plans left out].
  def shell_plan_menu_plans(budget)
    others = budget.user.budgets.not_deleted.where.not(id: budget.id)
    shown = others.order(:name, :id).limit(PLAN_MENU_LIMIT - 1).to_a
    plans = (shown + [ budget ]).sort_by { |plan| [ plan.name, plan.id ] }
    [ plans, others.count - shown.size ]
  end

  def shell_money_class(milliunits)
    milliunits.negative? ? "money money--negative" : "money"
  end
end
