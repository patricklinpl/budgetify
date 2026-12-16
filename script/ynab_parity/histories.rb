require_relative "model"

module YnabParity
  # Every sequence of one to three events, in date order, over November and
  # December 2026, with a few assignments to one category. 2,982 histories.
  module Histories
    MONTHS = %w[2026-11 2026-12 2027-01].freeze
    TODAY = "2026-12-31".freeze
    OPENING = 1_000_000
    ACCOUNTS = [ Account.new(:checking, :cash), Account.new(:visa, :card), Account.new(:mastercard, :card) ].freeze

    # Event name => rows of [account, category, amount, transfer_to]
    EVENTS = {
      cash_spending: [ [ :checking, :food, -30_000 ] ],
      visa_spending: [ [ :visa, :food, -30_000 ] ],
      mastercard_spending: [ [ :mastercard, :food, -20_000 ] ],
      cash_refund: [ [ :checking, :food, 10_000 ] ],
      visa_refund: [ [ :visa, :food, 10_000 ] ],
      uncategorized_cash: [ [ :checking, nil, -10_000 ] ],
      uncategorized_visa: [ [ :visa, nil, -10_000 ] ],
      visa_payment: [ [ :checking, nil, -10_000, :visa ], [ :visa, nil, 10_000, :checking ] ],
      visa_inflow_to_ready: [ [ :visa, :income, 10_000 ] ]
    }.freeze

    # [assigned in November, assigned in December]
    ASSIGNMENTS = [ [ 20_000, 0 ], [ 40_000, 0 ], [ 0, 40_000 ] ].freeze

    History = Struct.new(:label, :plan)

    # Histories where a card balance goes above zero are left out: the recording
    # has too little evidence there (#328 ROLL-04).
    def self.all(max_events: 3)
      slots = EVENTS.keys.product(MONTHS.first(2))
      (1..max_events).flat_map do |count|
        in_order = slots.repeated_permutation(count).select { |events| events.each_cons(2).all? { |a, b| a.last <= b.last } }
        assignments = count < 3 ? ASSIGNMENTS : ASSIGNMENTS.first(2)
        in_order.product(assignments).filter_map { |events, amounts| build(events, amounts) }
      end
    end

    def self.build(events, amounts)
      rows = [ Row.new(:checking, :income, "2026-11-01", OPENING) ]
      balances = Hash.new(0)
      events.each_with_index do |(name, month), index|
        EVENTS.fetch(name).each do |account, category, amount, transfer_to|
          rows << Row.new(account, category, format("%s-%02d", month, 5 + index), amount, transfer_to)
          balances[account] += amount
          return nil if account != :checking && balances[account].positive?
        end
      end
      assigned = MONTHS.first(2).zip(amounts).to_h { |month, amount| [ [ :food, month ], amount ] }
      label = "#{events.map { |name, month| "#{name} #{month}" }.join(", ")}; assigned #{amounts.map { |amount| format("%.2f", amount / 1000.0) }.join(" / ")}"
      History.new(label, Plan.new(ACCOUNTS, [ :food ], assigned, rows))
    end
    private_class_method :build
  end
end
