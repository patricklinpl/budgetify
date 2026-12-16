module Users
  # Split editor for one transaction (issue #60, slice 3): the parent total and
  # child rows (category, memo, outflow or inflow each, so mixed signs work).
  # Saving needs the children to add up to the total. When they do not, the
  # editor shows the mismatch and saves nothing; "Update Total" sets the total
  # to the children's sum in the form, and "Adjust Manually" returns to the
  # editor with the values kept (audit TX-SPLIT-01 to 04). A row's Payee can be
  # "To/From <account>": the row becomes a split transfer and the writer keeps
  # a counterpart row in that account (#60 split-transfer children).
  # Auto-Distribute is not built. Writes go through TransactionWriter; effects
  # follow the writer: the account moves by the parent once, each child moves
  # its own category or, for a transfer row, the other account.
  class TransactionSplitsController < ApplicationController
    layout "app_shell"

    EXTRA_ROWS = 2
    MAX_ROWS = 30
    TRANSFER_PREFIX = Users::TransactionsController::TRANSFER_PREFIX

    before_action :set_budget
    before_action :set_account
    before_action :set_transaction

    def edit
      @total = money_pair(@transaction.amount.to_i)
      @rows = @transaction.sub_transactions.not_deleted.order(:id).map { |sub| row_from(sub) }
      @rows.concat(Array.new(EXTRA_ROWS) { blank_row }) if @rows.size < 2
      @field_errors = {}
      @row_errors = {}
      @errors = []
      @mismatch = nil
    end

    def update
      read_form
      action = params[:split_action].to_s
      return rerender(:unprocessable_entity) if @errors.any? || @field_errors.any? || @row_errors.any?

      case action
      when "add_row"
        @rows << blank_row if @rows.size < MAX_ROWS
        @notice = "Row added. Nothing is saved until you press Save."
        rerender(:ok)
      when "update_total"
        @total = money_pair(sum_of_rows)
        @notice = "Total set to the split rows' sum. Nothing is saved until you press Save."
        rerender(:ok)
      when "adjust"
        @notice = "Back in the editor with your values kept. Nothing is saved yet."
        rerender(:ok)
      else
        save
      end
    end

    private
      def save
        entries = filled_rows
        return fail_with("Add at least one split row.") if entries.empty?

        total = parsed_total
        children = sum_of_rows
        if total != children
          @mismatch = { total: total, children: children, remainder: total - children }
          return rerender(:unprocessable_entity)
        end

        # Reference checks: changing the parent total on a reconciled split
        # warns; memo-only edits and moving amounts between children at the
        # same total do not. Mismatch and input errors are refused above first.
        if @transaction.cleared == "reconciled" && params[:confirm_reconciled] != "1" && total != @transaction.amount.to_i
          @reconciled_warning = params[:confirm_reconciled] != "0"
          return rerender(:unprocessable_entity)
        end

        begin
          Transaction.transaction { writer.update!(@transaction, attributes_for(total, entries), rebuild_subs: true) }
        rescue TransactionWriter::Invalid => e
          return fail_with(e.message)
        end
        announce_undo_notice
        register_path = users_budget_account_transactions_path(@budget.public_id, @account.public_id)
        keep_undo_history_for(register_path)
        redirect_to register_path, notice: "Split saved."
      end

      def attributes_for(total, entries)
        {
          "amount" => total, "category_id" => nil,
          "flag_color" => @transaction.flag_color, "flag_name" => @transaction.flag_name,
          "subtransactions" => entries.map { |row| entry_for(row) }
        }
      end

      def entry_for(row)
        entry = { "amount" => row[:amount], "category_id" => row[:category_id].presence, "memo" => row[:memo] }
        if row[:transfer_account]
          entry.merge("transfer_account_id" => row[:transfer_account].public_id, "category_id" => nil)
        elsif row[:payee].present?
          entry.merge("payee_name" => row[:payee])
        else
          entry
        end
      end

      def fail_with(message)
        @errors << message
        rerender(:unprocessable_entity)
      end

      def rerender(status)
        @total ||= money_pair(0)
        render :edit, status: status
      end

      def read_form
        @errors = []
        @field_errors = {}
        @row_errors = {}
        @mismatch = nil
        raw = params[:split].is_a?(ActionController::Parameters) ? params[:split] : ActionController::Parameters.new
        @total = { outflow: raw[:outflow].to_s.strip, inflow: raw[:inflow].to_s.strip }
        @total_parsed = parse_pair(@total, @field_errors, :total)
        @errors << "Enter a total outflow or inflow, not both." if @total[:outflow].present? && @total[:inflow].present?
        @errors << "Enter a total." if @total[:outflow].blank? && @total[:inflow].blank? && @field_errors.empty?

        rows = raw[:rows].respond_to?(:values) ? raw[:rows].values : []
        @rows = rows.first(MAX_ROWS).map do |entry|
          entry = entry.permit(:payee, :category_id, :memo, :outflow, :inflow)
          { payee: entry[:payee].to_s.strip, category_id: entry[:category_id].to_s, memo: entry[:memo].to_s, outflow: entry[:outflow].to_s.strip, inflow: entry[:inflow].to_s.strip }
        end
        @rows.each_with_index do |row, index|
          errors = {}
          row[:amount] = parse_pair(row, errors, :row)
          if row[:outflow].present? && row[:inflow].present?
            (@row_errors[index] ||= []) << "Enter an outflow or an inflow, not both."
          end
          if row[:category_id].present? && category_options.none? { |category| category.public_id == row[:category_id] }
            (@row_errors[index] ||= []) << "Choose a category from the list."
          end
          row_payee_errors(row).each { |message| (@row_errors[index] ||= []) << message }
          if !blank_row?(row) && row[:outflow].blank? && row[:inflow].blank?
            (@row_errors[index] ||= []) << "Enter an amount, or clear this row."
          end
          row[:field_errors] = errors
          (@row_errors[index] ||= []) << errors.values.first if errors.any?
        end
        refuse_added_inflow_lines
      end

      # #397 [engineering] Lines are rebuilt on save, so on an account that does
      # not offer "Inflow: Ready to Assign" the rule is a count: no more lines
      # may carry it than the stored live lines do. New card money must not
      # reach Ready to Assign through this editor (#399).
      def refuse_added_inflow_lines
        return if account_offers_inflow? || inflow_category_option.nil?

        carrying = @rows.each_index.select { |index| @rows[index][:category_id] == inflow_category_option.public_id }
        return if carrying.size <= stored_inflow_line_indexes.size

        (carrying - stored_inflow_line_indexes).each do |index|
          (@row_errors[index] ||= []) << "Choose a category from the list."
        end
      end

      def account_offers_inflow?
        return @account_offers_inflow if defined?(@account_offers_inflow)

        @account_offers_inflow = @account.inflow_category_option.present?
      end

      # Positions of the stored live lines that carry the category, in the order
      # the editor lists them.
      def stored_inflow_line_indexes
        @stored_inflow_line_indexes ||= stored_lines.each_index.select { |index| stored_lines[index].category_id == inflow_category_option&.id }
      end

      def stored_lines
        @stored_lines ||= @transaction.sub_transactions.not_deleted.includes(:category).order(:id).to_a
      end

      # On an account that does not offer the category, only a line whose stored
      # or submitted value is that category lists it.
      def category_options_for(row, index)
        inflow = inflow_category_option
        return category_options if inflow.nil? || account_offers_inflow? || row[:category_id] == inflow.public_id || stored_inflow_line_indexes.include?(index)

        category_options.reject { |category| category.id == inflow.id }
      end
      helper_method :category_options_for

      # A row's payee: blank, an ordinary payee name, or "To/From <account>" for
      # a split transfer. A transfer row needs no category, so one chosen with it
      # is refused rather than silently dropped (as in the register editor).
      def row_payee_errors(row)
        return [ "Payee must be 200 characters or fewer." ] if row[:payee].length > 200
        return [] unless row[:payee].downcase.start_with?(TRANSFER_PREFIX.downcase)

        wanted = row[:payee][TRANSFER_PREFIX.length..].strip.downcase
        matches = @budget.accounts.not_deleted.where.not(id: @account.id).select { |account| account.name.downcase == wanted }
        open_matches = matches.reject(&:closed?)
        # Editing keeps a row's current target valid after that account closed.
        open_matches = matches.select { |account| current_transfer_account_ids.include?(account.id) } if open_matches.empty?
        return [ "There is no other open account with that name. Choose a To/From entry from the list." ] if open_matches.empty?
        return [ "More than one open account has that name, so the transfer would be ambiguous. Rename one of the accounts first." ] if open_matches.size > 1
        return [ "A split row can only transfer between two checking, savings or cash accounts for now." ] unless sub_transfer_eligible?(@account) && sub_transfer_eligible?(open_matches.first)
        return [ "A transfer row does not use a category. Clear the category or the payee." ] if row[:category_id].present?

        row[:transfer_account] = open_matches.first
        []
      end

      def current_transfer_account_ids
        @current_transfer_account_ids ||= @transaction.sub_transactions.not_deleted.where.not(transfer_account_id: nil).pluck(:transfer_account_id)
      end

      def sub_transfer_eligible?(account)
        account.on_budget? && TransactionWriter::SUB_TRANSFER_ACCOUNT_TYPES.include?(account.type)
      end

      # The "To/From <account>" entries the Payee list offers: other open cash
      # accounts, when this split's account is one too. Names shared by two
      # accounts are left out as ambiguous.
      def transfer_options
        @transfer_options ||= if sub_transfer_eligible?(@account)
          @budget.accounts.not_deleted.where(closed: false).where.not(id: @account.id).order(:name).select { |account| sub_transfer_eligible?(account) }
            .group_by { |account| account.name.downcase }.values.select(&:one?).flatten.map { |account| "#{TRANSFER_PREFIX}#{account.name}" }
        else
          []
        end
      end
      helper_method :transfer_options

      def parse_pair(source, errors, _scope)
        value = nil
        %i[outflow inflow].each do |key|
          next if source[key].blank?

          parsed = AssignedExpression.parse(source[key])
          if parsed.error
            errors[key] = parsed.error
          elsif parsed.milliunits.negative?
            errors[key] = "Enter a positive amount"
          else
            value = (key == :inflow ? parsed.milliunits : -parsed.milliunits)
          end
        end
        value
      end

      def parsed_total
        @total_parsed.to_i
      end

      def filled_rows
        @rows.reject { |row| blank_row?(row) }
      end

      def sum_of_rows
        filled_rows.sum { |row| row[:amount].to_i }
      end

      def blank_row?(row)
        row[:payee].blank? && row[:category_id].blank? && row[:memo].blank? && row[:outflow].blank? && row[:inflow].blank?
      end

      def blank_row
        { payee: "", category_id: "", memo: "", outflow: "", inflow: "", field_errors: {} }
      end

      def row_from(sub)
        payee = sub.transfer_account ? "#{TRANSFER_PREFIX}#{sub.transfer_account.name}" : sub.payee&.name.to_s
        { payee: payee, category_id: sub.category&.public_id.to_s, memo: sub.memo.to_s, field_errors: {} }.merge(money_pair(sub.amount.to_i))
      end

      def money_pair(milliunits)
        { outflow: milliunits.negative? ? plain_money(-milliunits) : "", inflow: milliunits.positive? ? plain_money(milliunits) : "" }
      end

      def plain_money(milliunits)
        format("%.2f", milliunits / 1000.0)
      end

      def stored_total = money_pair(@transaction.amount.to_i)
      helper_method :stored_total

      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def set_account
        @account = @budget.accounts.not_deleted.find_by!(public_id: params[:account_public_id])
      end

      def set_transaction
        @transaction = @budget.transactions.not_deleted.find_by!(public_id: params[:transaction_public_id], account_id: @account.id)
        return unless @transaction.transfer_account_id.present?

        # A transfer row itself (or the other side of a split transfer) is not
        # split; a split's rows can transfer instead.
        redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), alert: "A transfer cannot be split here. To split money into a transfer, split an ordinary transaction and choose To/From an account as a row's payee. Nothing was changed."
      end

      def writer
        @writer ||= TransactionWriter.new(@budget, history: undo_history)
      end

      def category_options
        @category_options ||= begin
          options = @budget.categories.not_deleted.where(internal: false, payment_account_id: nil).order(:name).to_a
          inflow = inflow_category_option
          inflow ? ([ inflow ] + options) : options
        end
      end

      # #397 the rule lives in Account#inflow_category_option; a row that already
      # carries the category keeps it as an option so saving another field
      # does not drop it.
      def inflow_category_option
        @inflow_category_option ||= @account.inflow_category_option(keeping: stored_lines.filter_map(&:category).find(&:internal?))
      end
      helper_method :category_options

      def milliunits_text(value)
        amount = value.to_i
        format("%s$%.2f", amount.negative? ? "-" : "", amount.abs / 1000.0)
      end
      helper_method :milliunits_text
  end
end
