module Users
  # Account add and edit pages in the app shell (issue #55). Every lookup is
  # scoped to the current user's plan; other users' ids are a 404.
  class AccountsController < ApplicationController
    layout "app_shell"

    before_action :set_budget
    before_action :set_account, only: %i[edit update destroy close reopen dismiss_banner adjust loan_activity loan_payment star]

    # Types offered on the form. [reference, captured 2026-12-01] the loan
    # types follow YNAB's "Mortgages and Loans" order: Mortgage, Auto Loan,
    # Student Loan, Personal Loan, Medical Debt, Other Debt (#66 LOAN-08
    # Slice F).
    TYPE_OPTIONS = [
      [ "Checking", "checking" ], [ "Savings", "savings" ], [ "Cash", "cash" ],
      [ "Credit Card", "creditCard" ], [ "Line of Credit", "lineOfCredit" ],
      [ "Asset (tracking)", "otherAsset" ], [ "Liability (tracking)", "otherLiability" ],
      [ "Mortgage", "mortgage" ], [ "Auto Loan", "autoLoan" ],
      [ "Student Loan", "studentLoan" ], [ "Personal Loan", "personalLoan" ],
      [ "Medical Debt", "medicalDebt" ], [ "Other Debt", "otherDebt" ]
    ].freeze
    UNAVAILABLE_TYPES = [].freeze
    RATE_PATTERN = /\A\d{1,3}(\.\d{1,3})?\z/
    PAIR_CHOICES = %w[none existing new].freeze
    ESCROW_CHOICES = %w[no yes].freeze
    PAYMENT_MESSAGE = "Enter the minimum monthly payment as a number such as 300.00.".freeze
    ESCROW_MESSAGE = "Enter the monthly escrow amount as a number such as 20.00.".freeze

    def new
      @form = blank_form
      @errors = []
    end

    # Inline errors keyed by the input's DOM id (#55 ACCT-VALID-01, #70
    # FRM-05): each message renders next to its field, linked by
    # aria-describedby, and again in the summary as a link to that field.
    def field_errors
      @field_errors ||= {}
    end
    helper_method :field_errors

    def create
      attrs = account_params
      @form = blank_form.merge(attrs.to_h.symbolize_keys.transform_values { |v| v.to_s.strip }.slice(*blank_form.keys))
      @field_errors = validate_new(@form)
      @errors = @field_errors.values
      return render(:new, status: :unprocessable_entity) if @errors.any?

      account = nil
      Account.transaction do
        attributes = { "name" => @form[:name], "type" => @form[:type], "balance" => to_milliunits(@form[:balance]) }
        if loan_type?(@form[:type])
          attributes["balance"] = -attributes["balance"]
          attributes.merge!(loan_attributes)
        end
        account = Account.open!(budget: @budget, attributes: attributes)
      end
      redirect_to users_budget_path(@budget.public_id, account: account.public_id), notice: "Account added."
    rescue ActiveRecord::RecordInvalid => e
      @errors = [ e.record.errors.full_messages.to_sentence ]
      render :new, status: :unprocessable_entity
    end

    def edit
      @form = edit_form
      @errors = []
    end

    def update
      @metadata_version = params.fetch(:metadata_version) { metadata_version }.to_s
      attrs = params[:account].is_a?(ActionController::Parameters) ? params[:account].permit(:name, :note, :type, :rate, :payment, :escrow, :pair_category) : ActionController::Parameters.new.permit
      @form = { name: attrs[:name].to_s.strip, note: attrs[:note].to_s }
      # [reference, captured 2026-12-01] Edit Account on a loan also takes the
      # interest rate, minimum monthly payment and (mortgages only) the
      # monthly escrow or fee amount; the loan simply recomputes, with no
      # apply-going-forward dialog. A key absent from the submission keeps
      # its current value; the edit form always submits all three.
      if @account.loan?
        current = edit_form
        # #66 LOAN-08 Slice F: [reference, captured 2026-12-01] the Edit
        # Account dialog's Loan Type select offers all six subtypes and the
        # subtype is changeable in place. [engineering] the switch is
        # relabel-only: rate, minimum, escrow, pairing and every projection
        # carry over unchanged (the reference's own effect is unobserved -
        # next-capture list).
        @form[:type] = attrs.key?(:type) ? attrs[:type].to_s : @account.type
        @form.merge!(rate: attrs.key?(:rate) ? attrs[:rate].to_s.strip : current[:rate],
          payment: attrs.key?(:payment) ? attrs[:payment].to_s.strip : current[:payment],
          escrow: attrs.key?(:escrow) ? attrs[:escrow].to_s.strip : current[:escrow],
          pair_category: attrs.key?(:pair_category) ? attrs[:pair_category].to_s : current[:pair_category])
      end
      return metadata_conflict if stale_metadata?

      @field_errors = {}
      name_error = account_name_error(@form[:name], record: @account)
      @field_errors["account_name"] = name_error if name_error
      @field_errors["account_note"] = "The note can be up to 2000 characters." if @form[:note].length > 2000
      @field_errors.merge!(validate_loan_edit(@form)) if @account.loan?
      @errors = @field_errors.values
      return render(:edit, status: :unprocessable_entity) if @errors.any?

      updates = { name: @form[:name], note: @form[:note].presence }
      if @account.loan?
        updates[:type] = @form[:type]
        updates[:interest_rate] = BigDecimal(@form[:rate])
        updates[:minimum_payment] = to_milliunits(@form[:payment])
        # Pair/Unpair (#66 LOAN-08 Slice C3): [reference, captured 2026-12-01]
        # pairing is plain data - no transactions, assignments or targets move.
        updates[:paired_category_id] = pair_category_for(@form[:pair_category])&.id
        # [reference, captured 2026-12-01] the escrow amount is mortgage-only
        # and saves when the dialog's Loan Type is Mortgage, whatever the
        # account's previous subtype (Auto Loan -> Mortgage with $50.00
        # escrow gains the escrow, its "Escrow Held" register line and the
        # balance fold). A blank field clears the amount: the line goes and
        # the balance restores with no adjustment transaction. [engineering]
        # switching away from Mortgage strips the escrow and its line: the
        # reference traps the amount into Today's Balance on save, but this
        # Edit Account has no balance field, and stripping is the clean
        # two-step the reference itself documents.
        if @form[:type] == "mortgage"
          updates[:escrow] = attrs.key?(:escrow) ? (@form[:escrow].present? ? to_milliunits(@form[:escrow]) : nil) : @account.escrow
        else
          updates[:escrow] = nil
        end
      end
      # The loan settings and their ledger hold must commit together. The
      # hold helper joins this transaction and re-reads under the same lock.
      saved = Account.transaction do
        @account = @budget.accounts.not_deleted.lock.find(@account.id)
        next false if stale_metadata?
        next true if !@account.loan? && unchanged_metadata?

        @account.update!(updates)
        @account.sync_escrow_hold!(updates[:escrow]) if @account.loan?
        true
      end
      return metadata_conflict unless saved

      redirect_to users_budget_path(@budget.public_id, account: @account.public_id), notice: "Account saved."
    end

    # NAV-01: a shortcut, not a move between account groups.
    def star
      return head :not_found unless @account.star_shortcut_available?
      return head :unprocessable_entity unless %w[on off].include?(params[:mode])

      starred = params[:mode] == "on"
      @account.update!(starred: starred) if @account.starred? != starred
      redirect_to users_budget_path(@budget.public_id, account: @account.public_id),
                  notice: (starred ? "Account starred." : "Account unstarred.")
    end

    # #405: the form carries the balance the page showed, in milliunits. A form
    # without it is taken to have shown zero, so it can never write an
    # adjustment nobody confirmed. A loan at zero sends 0 and is checked like
    # any other account; a loan's nonzero close sends no balance and is not.
    def close
      shown = Integer(params[:shown_balance].to_s, 10, exception: false)
      shown ||= 0 unless @account.loan?
      @account.close!(expected_balance: shown)
      redirect_to edit_users_budget_account_path(@budget.public_id, @account.public_id), notice: "Account closed."
    rescue Account::StaleBalance => e
      @account.reload
      @form = edit_form
      @errors = [ "#{e.message} It is now #{@budget.currency_format.format_milliunits(@account.balance)}. Check the new amount and close again." ]
      render :edit, status: :unprocessable_entity
    rescue Account::Blocked => e
      @form = edit_form
      @errors = [ e.message ]
      render :edit, status: :unprocessable_entity
    end

    def reopen
      @account.reopen!
      redirect_to edit_users_budget_account_path(@budget.public_id, @account.public_id),
                  notice: (@account.balance.zero? ? "Account reopened at zero." : "Account reopened.")
    end

    # #66 LOAN-08 [reference, captured 2026-12-02]: the X on the celebration
    # and pairing banners dismisses them for good; they stay gone after a
    # reload and a re-open. Loans only; any other banner name is ignored.
    BANNER_COLUMNS = { "celebration" => :celebration_dismissed_at, "pair" => :pair_banner_dismissed_at }.freeze

    # #66 LOAN-08 [reference-inferred, captured 2026-12-02]: the simulator
    # banner's dismissal is global, so it is stored on the budget.
    def dismiss_banner
      if params[:banner].to_s == "simulator"
        @budget.update!(simulator_banner_dismissed_at: Time.current)
      else
        column = BANNER_COLUMNS[params[:banner].to_s]
        @account.update!(column => Time.current) if column && @account.loan?
      end
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id)
    end

    # Manual Balance Adjustment: tracking accounts (TRACK-01), loans (#66
    # LOAN-08 Slice C2) and on-budget accounts (#405). An on-budget adjustment
    # is an Undo step like any added row. The form also carries the balance
    # the page showed, in milliunits: saving the prefilled amount untouched
    # writes nothing, even if it was rounded to a whole cent or the balance
    # has moved since. Without that field there is no such check.
    def adjust
      # Accept a prefilled or pasted currency value ("$9,750.00") under the
      # shared whole-cent rules; the typed text is kept on a refusal.
      raw = params[:adjustment]
      @adjustment_text = raw.is_a?(ActionController::Parameters) ? raw[:balance].to_s.strip : ""
      target, error = parse_money(@adjustment_text, subject: "The new balance",
        invalid: "Enter the new balance as a number such as 1000.00 or -50.25.")

      shown = Integer(params[:shown_balance].to_s, 10, exception: false)
      if error.nil? && shown && target == Account.whole_cents(@account.loan? ? -shown : shown)
        return redirect_to(users_budget_path(@budget.public_id, account: @account.public_id), notice: "Balance unchanged.")
      end

      # [reference, captured 2026-12-01] a loan's Today's Balance takes the
      # amount owed as a positive number; the automatic adjustment lands on
      # the same side as the opening row.
      error = "Enter the loan balance as the amount you owe, not a negative number." if error.nil? && @account.loan? && target.negative?
      if error
        @form = edit_form
        @field_errors = { "adjustment_balance" => error }
        @errors = @field_errors.values
        return render(:edit, status: :unprocessable_entity)
      end
      target = -target if @account.loan?

      @account.adjust_balance!(target, history: undo_history)
      announce_undo_notice
      redirect_to users_budget_path(@budget.public_id, account: @account.public_id), notice: "Balance adjusted."
    rescue Account::Blocked => e
      @form = edit_form
      @errors = [ e.message ]
      render :edit, status: :unprocessable_entity
    end

    # Loan Interest, Fee or Credit (#66 LOAN-03). Balance-only records.
    def loan_activity
      raw = params[:activity].is_a?(ActionController::Parameters) ? params[:activity].permit(:kind, :amount, :date, :memo, :request_id) : ActionController::Parameters.new.permit
      text = raw[:amount].to_s.strip
      date = Date.iso8601(raw[:date].to_s) rescue nil
      errors = []
      errors << "Enter the amount as a number above zero, such as 20.00." unless positive_money?(text)
      errors << "Enter a valid date." unless date
      errors << "The memo can be up to 200 characters." if raw[:memo].to_s.length > 200
      if errors.any?
        @form = edit_form
        @errors = errors
        return render(:edit, status: :unprocessable_entity)
      end

      @account.record_loan_activity!(kind: raw[:kind].to_s, amount: to_milliunits(text), date: date,
        memo: raw[:memo].to_s.strip, request_id: raw[:request_id].to_s.presence, history: undo_history)
      redirect_to users_budget_path(@budget.public_id, account: @account.public_id), notice: "Loan #{raw[:kind]} recorded."
    rescue Account::Blocked => e
      @form = edit_form
      @errors = [ e.message ]
      render :edit, status: :unprocessable_entity
    end

    # Records a loan payment from one of the plan's cash or credit accounts
    # (#66 LOAN-04). [reference, observed 2026-11-30] the full amount moves;
    # the paired category's Available can go negative; Ready to Assign is
    # untouched. The source row carries payee "Payment: <loan name>".
    # The Nov 30 loan read a full-amount drop because it had a recorded
    # interest that month (not its opening date);
    # LOAN-08 Slice B holds estimated interest and escrow back when the
    # month has a start balance (Account#record_loan_payment!).
    def loan_payment
      raw = params[:payment].is_a?(ActionController::Parameters) ? params[:payment].permit(:from_account_id, :amount, :date, :memo, :request_id) : ActionController::Parameters.new.permit
      text = raw[:amount].to_s.strip
      date = Date.iso8601(raw[:date].to_s) rescue nil
      from = @budget.accounts.not_deleted.find_by(public_id: raw[:from_account_id].to_s)
      errors = []
      errors << "Choose an account to pay from." if from.nil?
      errors << "Enter the amount as a number above zero, such as 20.00." unless positive_money?(text)
      errors << "Enter a valid date." unless date
      errors << "The memo can be up to 200 characters." if raw[:memo].to_s.length > 200
      if errors.any?
        @form = edit_form
        @errors = errors
        return render(:edit, status: :unprocessable_entity)
      end

      @account.record_loan_payment!(from_account: from, amount: to_milliunits(text), date: date,
        memo: raw[:memo].to_s.strip, request_id: raw[:request_id].to_s.presence, history: undo_history)
      redirect_to users_budget_path(@budget.public_id, account: @account.public_id), notice: "Payment recorded from #{from.name}."
    rescue Account::Blocked => e
      @form = edit_form
      @errors = [ e.message ]
      render :edit, status: :unprocessable_entity
    end

    def destroy
      @account.delete_opening_only!
      redirect_to users_budget_path(@budget.public_id), notice: "Account deleted."
    rescue Account::Blocked => e
      @form = edit_form
      @errors = [ e.message ]
      render :edit, status: :unprocessable_entity
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def set_account
        @account = @budget.accounts.not_deleted.find_by!(public_id: params[:public_id])
      end

      def account_params
        raw = params[:account]
        raw.is_a?(ActionController::Parameters) ? raw.permit(:name, :type, :balance, :rate, :payment, :escrow_choice, :escrow, :pair, :pair_category, :pair_name, :pair_group) : ActionController::Parameters.new.permit
      end

      def blank_form
        { name: "", type: "", balance: "", rate: "", payment: "", escrow_choice: "no", escrow: "", pair: "none", pair_category: "", pair_name: "", pair_group: "" }
      end

      def loan_type?(type)
        Account::LOAN_TYPES.include?(type)
      end

      # ACCT-VALID-01: name, type and balance are checked independently, so
      # every omitted or malformed field gets its own message at once.
      def validate_new(form)
        errors = {}
        errors["account_name"] = account_name_error(form[:name])
        errors["account_type"] = "Choose an account type." unless Account::SAVE_TYPES.include?(form[:type]) || loan_type?(form[:type])
        balance, error = parse_money(form[:balance], subject: "The current balance",
          invalid: "Enter the current balance as a number such as 1000.00 or -50.25.")
        errors["account_balance"] = error if error
        errors.merge!(validate_loan(form, balance)) if loan_type?(form[:type])
        errors.compact
      end

      # balance is nil when the balance itself was refused; the loan's own
      # sign rule only applies to a parsed amount.
      def validate_loan(form, balance)
        errors = {}
        errors["account_balance"] = "Enter the loan balance as the amount you owe, not a negative number." if balance&.negative?
        errors["account_rate"] = "Enter the interest rate as a percentage from 0 to 100, such as 6 or 4.25." unless form[:rate].match?(RATE_PATTERN) && form[:rate].to_d <= 100
        _, error = parse_money(form[:payment], subject: "The minimum monthly payment", invalid: PAYMENT_MESSAGE, min: 0)
        errors["account_payment"] = error if error
        errors["account_pair"] = "Choose how to pair a category." unless PAIR_CHOICES.include?(form[:pair])
        # [reference, audit 2026-11-30] a mortgage setup asks whether the loan
        # has an escrow or impound account; Yes takes the monthly amount. The
        # question is mortgage-only: other loan types neither validate nor
        # store it, matching the gated form fields.
        if form[:type] == "mortgage"
          errors["account_escrow_choice"] = "Choose whether the loan has an escrow account." unless ESCROW_CHOICES.include?(form[:escrow_choice])
          if form[:escrow_choice] == "yes"
            _, error = parse_money(form[:escrow], subject: "The monthly escrow amount", invalid: ESCROW_MESSAGE, min: 0)
            errors["account_escrow"] = error if error
          end
        end
        case form[:pair]
        when "existing"
          errors["account_pair_category"] = "Choose a category to pair, or skip pairing." unless paired_category(form)
        when "new"
          group = pair_group(form)
          errors["account_pair_group"] = "Choose a category group for the new category." unless group
          errors["account_pair_name"] = paired_category_name_error(form[:pair_name], group)
        end
        errors
      end

      # Whole-cent money input (the tracked #55 repair gap; #70 FRM-02 and
      # PR #76 policy: displayed and stored values always agree). The server
      # applies the same rules as the shared currency field in the browser
      # (AssignedExpression mirrors currency_expression.js): "$", spaces and
      # thousands commas are accepted, and a fraction of a cent is refused,
      # never rounded. Returns [milliunits, nil] or [nil, message]; min: 0
      # also refuses a negative amount with the field's own message.
      def parse_money(text, subject:, invalid:, min: nil)
        result = AssignedExpression.parse(text.to_s)
        message = if result.error.nil?
          invalid if min && result.milliunits < min
        elsif result.error.include?("whole cents")
          "#{subject} can have at most 2 decimal places (whole cents)."
        elsif result.error.include?("too large")
          "#{subject} is too large."
        else
          invalid
        end
        message ? [ nil, message ] : [ result.milliunits, nil ]
      end

      def positive_money?(text)
        milliunits, = parse_money(text, subject: "The amount", invalid: "invalid")
        milliunits&.positive? || false
      end

      def paired_category(form)
        @budget.categories.not_deleted.where(internal: false, payment_account_id: nil).find_by(public_id: form[:pair_category])
      end

      # A loan's "new category" is created in the chosen group, so it takes
      # Add Category's empty and duplicate rules (#403).
      def paired_category_name_error(name, group)
        return "The category name is required." if name.to_s.strip.empty?
        return "Enter a name for the new category, up to #{PlanLifecycle::MAX_NAME_LENGTH} characters." unless PlanLifecycle.clean_name(name)
        return nil unless group
        return "A category with this name already exists in this group" if NameCheck.category_taken?(group, name)

        nil
      end

      def pair_group(form)
        @budget.category_groups.not_deleted.where(internal: false).find_by(public_id: form[:pair_group])
      end

      # The new category is created inside the same transaction as the loan, so
      # a failed setup leaves neither behind.
      def loan_attributes
        category = case @form[:pair]
        when "existing" then paired_category(@form)
        when "new" then @budget.categories.create!(category_group: pair_group(@form), name: PlanLifecycle.clean_name(@form[:pair_name]))
        end
        { "interest_rate" => BigDecimal(@form[:rate]), "minimum_payment" => to_milliunits(@form[:payment]),
          "escrow" => (@form[:type] == "mortgage" && @form[:escrow_choice] == "yes" ? to_milliunits(@form[:escrow]) : nil),
          "paired_category_id" => category&.id }
      end

      # Only called on text that parse_money already accepted.
      def to_milliunits(text)
        AssignedExpression.parse(text.to_s).milliunits
      end

      # The edit form covers name and note for every account, plus the loan
      # fields (rate, minimum payment, mortgage escrow) for loan accounts.
      # #55 ACCT-03 engineering policy, following #622. Ledger activity
      # alone must not invalidate a nickname or note draft.
      def metadata_version
        Digest::SHA256.hexdigest([ @account.public_id, @account.name, @account.note ].to_json)
      end

      def stale_metadata?
        return false if @metadata_version == metadata_version
        # An identical retry has nothing to overwrite. Loans carry additional settings.
        @account.loan? || !unchanged_metadata?
      end

      def unchanged_metadata?
        @form[:name] == @account.name && @form[:note].presence == @account.note
      end

      def metadata_conflict
        @metadata_version = metadata_version
        @metadata_conflict = true
        @errors = [ "Another edit changed this account. Saving again will replace the current values with your draft." ]
        render :edit, status: :unprocessable_entity
      end

      def edit_form
        # Refused account actions also rebuild the editor from this record.
        # Loan validation reads these defaults too, so preserve any submitted version.
        @metadata_version ||= metadata_version
        form = { name: @account.name, note: @account.note.to_s }
        if @account.loan?
          form[:type] = @account.type
          form[:rate] = @account.interest_rate ? @account.interest_rate.to_s("F").sub(/\.0+\z/, "") : ""
          form[:payment] = @account.minimum_payment ? from_milliunits(@account.minimum_payment) : ""
          form[:escrow] = @account.escrow ? from_milliunits(@account.escrow) : ""
          form[:pair_category] = @account.paired_category&.public_id.to_s
        end
        form
      end

      # Pair targets match setup eligibility: live, non-internal categories
      # that are not a credit card's payment category. Blank means unpaired.
      def pair_category_for(public_id)
        return nil if public_id.blank?
        @budget.categories.not_deleted.where(internal: false, payment_account_id: nil).find_by(public_id: public_id)
      end

      def pair_categories
        @pair_categories ||= PlanOrder.categories(@budget.categories.not_deleted.where(internal: false, payment_account_id: nil))
      end
      helper_method :pair_categories

      def validate_loan_edit(form)
        errors = {}
        errors["account_type"] = "Choose a loan type." unless Account::LOAN_TYPES.include?(form[:type])
        errors["account_rate"] = "Enter the interest rate as a percentage from 0 to 100, such as 6 or 4.25." unless form[:rate].match?(RATE_PATTERN) && form[:rate].to_d <= 100
        _, error = parse_money(form[:payment], subject: "The minimum monthly payment", invalid: PAYMENT_MESSAGE, min: 0)
        errors["account_payment"] = error if error
        if form[:type] == "mortgage" && form[:escrow].present?
          _, error = parse_money(form[:escrow], subject: "The monthly escrow amount", invalid: ESCROW_MESSAGE, min: 0)
          errors["account_escrow"] = error if error
        end
        if form.key?(:pair_category) && form[:pair_category].present? && pair_category_for(form[:pair_category]).nil?
          errors["account_pair_category"] = "Choose a category to pair, or leave the loan unpaired."
        end
        errors
      end

      def from_milliunits(value)
        format("%.2f", value / 1000.0)
      end

      # [reference] both messages on rename: fixtures accounts/rename_account/
      # {empty_name,duplicate_name_save}.json. [inferred] adding an account
      # follows the same rule (#403).
      def account_name_error(name, record: nil)
        return "The account name is required." if name.to_s.strip.empty?
        return "Enter an account name of up to #{PlanLifecycle::MAX_NAME_LENGTH} characters, without control characters." unless PlanLifecycle.clean_name(name)
        return "This account name already exists." if NameCheck.taken?(@budget.accounts, name, record: record)

        nil
      end
  end
end
