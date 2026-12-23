module Users
  # What the split editor of a transaction (#60) and the split editor of a
  # scheduled transaction (#407) share: reading the form, the row rules, the
  # payee and category choices and the #397 rule for "Inflow: Ready to Assign"
  # lines. The controller saves the lines, sets @budget and @account, and
  # provides #stored_lines: the live lines of the row being split, in the order
  # the editor lists them.
  module SplitEditing
    extend ActiveSupport::Concern

    EXTRA_ROWS = 2
    MAX_ROWS = 30

    included do
      layout "app_shell"
      before_action :set_budget
      before_action :set_account
      helper_method :category_options_for, :transfer_options, :row_transfer_labels, :row_kept_ordinary_payee, :category_options, :milliunits_text
    end

    def update
      @fingerprint = params[:fingerprint]
      read_form
      action = params[:split_action].to_s
      # Refused before the row errors: those were read against the stored lines,
      # which are no longer the ones the form showed.
      return fail_with(stale_message) if %w[add_row update_total adjust].exclude?(action) && stale?(stored_lines)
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
      def load_editor(amount)
        @fingerprint = fingerprint(stored_lines)
        @total = money_pair(amount.to_i)
        @rows = stored_lines.map { |line| row_from(line) }
        @rows.concat(Array.new(EXTRA_ROWS) { blank_row }) if @rows.size < 2
        @field_errors = {}
        @row_errors = {}
        @errors = []
        @mismatch = nil
      end

      # What the editor showed (#414): the row's total and category and its live
      # lines. A line's creation time is in it because a rebuilt line can get
      # the id of the one it replaced. Its Payee text is in it because a save
      # reads that text: a renamed payee or account changes what it means. A
      # category is sent by id, so its name is not. [engineering]
      def fingerprint(lines)
        shown = lines.map { |line| [ line.id, line.created_at.utc.iso8601(6), line.amount, line.category_id, line.payee_id, line.transfer_account_id, line_payee(line), line.memo.to_s ] }
        Digest::SHA256.hexdigest([ split_record.amount, split_record.category_id, shown ].to_json)
      end

      # A form that sends no fingerprint is accepted. Called before the save
      # and again under the row's lock.
      def stale?(lines)
        !@fingerprint.nil? && @fingerprint.to_s != fingerprint(lines)
      end

      # The filled rows and their total when they can be saved; otherwise nil,
      # with the refusal rendered.
      def balanced_entries
        entries = filled_rows
        if entries.empty?
          fail_with("Add at least one split row.")
          return
        end

        total = parsed_total
        children = sum_of_rows
        return [ total, entries ] if total == children

        @mismatch = { total: total, children: children, remainder: total - children }
        rerender(:unprocessable_entity)
        nil
      end

      def entry_for(row)
        entry = { "amount" => row[:amount], "category_id" => row[:category_id].presence, "memo" => row[:memo] }
        if row[:transfer_account]
          entry.merge("transfer_account_id" => row[:transfer_account].public_id, "category_id" => nil)
        elsif row[:kept_payee]
          entry.merge("payee_id" => row[:kept_payee].public_id)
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
          entry = entry.is_a?(ActionController::Parameters) ? entry.permit(:payee, :category_id, :memo, :outflow, :inflow) : {}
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
          row_payee_errors(row, index).each { |message| (@row_errors[index] ||= []) << message }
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

      # On an account that does not offer the category, only a line whose stored
      # or submitted value is that category lists it.
      def category_options_for(row, index)
        inflow = inflow_category_option
        return category_options if inflow.nil? || account_offers_inflow? || row[:category_id] == inflow.public_id || stored_inflow_line_indexes.include?(index)

        category_options.reject { |category| category.id == inflow.id }
      end

      # A row's payee: blank, an ordinary payee name, or "To/From <account>" for
      # a split transfer. A transfer row needs no category, so one chosen with it
      # is refused rather than silently dropped (as in the register editor).
      def row_payee_errors(row, index)
        line = kept_line(row, index)
        return [ "Payee must be 200 characters or fewer." ] if row[:payee].length > 200 && !line

        if line
          # [engineering] Text the person did not change is never looked up
          # again, as in the register: the line stays ordinary or keeps its account.
          unless (target = line.transfer_account)
            # By id: looking the name up again can find or create another payee.
            payee = line.payee
            row[:kept_payee] = payee if payee && !payee.deleted && !payee.transfer_payee?
            return []
          end
        else
          # "Payment:" text is an ordinary payee here: a line cannot pay a loan.
          return [] unless PayeeText.transfer?(row[:payee])

          matches = @budget.accounts.not_deleted.where.not(id: @account.id).select { |account| PayeeText.names_account?(account, row[:payee]) }
          open_matches = matches.reject(&:closed?)
          # Editing keeps a row's current target valid after that account closed.
          open_matches = matches.select { |account| current_transfer_account_ids.include?(account.id) } if open_matches.empty?
          return [ "There is no other open account with that name. Choose a To/From entry from the list." ] if open_matches.empty?
          return [ "More than one open account has that name, so the transfer would be ambiguous. Rename one of the accounts first." ] if open_matches.size > 1

          target = open_matches.first
        end
        return [ "A split row can only transfer between two checking, savings or cash accounts for now." ] unless sub_transfer_eligible?(@account) && sub_transfer_eligible?(target)
        return [ "A transfer row does not use a category. Clear the category or the payee." ] if row[:category_id].present?

        row[:transfer_account] = target
        []
      end

      # What the Payee field of a stored line shows.
      def line_payee(line)
        line.transfer_account ? "#{PayeeText::TRANSFER_PREFIX}#{line.transfer_account.name}" : line.payee&.name.to_s
      end

      # The stored line whose payee text this row still shows, or nil. The editor
      # lists the stored lines first and in order, and never removes a row.
      def kept_line(row, index)
        line = stored_lines[index]
        line if line && row[:payee].present? && row[:payee] == line_payee(line).strip
      end

      def row_kept_ordinary_payee(row, index)
        line = stored_lines[index]
        line_payee(line).strip if line && line.transfer_account.nil? && line.payee
      end

      # The labels that turn this row's text into a transfer. A stored transfer
      # line keeps its own, even to an account that has closed since.
      def row_transfer_labels(index)
        names = transfer_options
        line = stored_lines[index]
        names += [ line_payee(line).strip ] if line&.transfer_account
        names.uniq.to_h { |name| [ name, "Category not needed" ] }
      end

      def current_transfer_account_ids
        @current_transfer_account_ids ||= stored_lines.filter_map(&:transfer_account_id)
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
            .group_by { |account| account.name.downcase }.values.select(&:one?).flatten.map { |account| "#{PayeeText::TRANSFER_PREFIX}#{account.name}" }
        else
          []
        end
      end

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
        { payee: line_payee(sub), category_id: sub.category&.public_id.to_s, memo: sub.memo.to_s, field_errors: {} }.merge(money_pair(sub.amount.to_i))
      end

      def money_pair(milliunits)
        { outflow: milliunits.negative? ? plain_money(-milliunits) : "", inflow: milliunits.positive? ? plain_money(milliunits) : "" }
      end

      def plain_money(milliunits)
        format("%.2f", milliunits / 1000.0)
      end

      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def set_account
        @account = @budget.accounts.not_deleted.find_by!(public_id: params[:account_public_id])
      end

      def category_options
        @category_options ||= begin
          options = PlanOrder.categories(@budget.categories.not_deleted.where(internal: false, payment_account_id: nil)).includes(:category_group).to_a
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

      def milliunits_text(value)
        amount = value.to_i
        format("%s$%.2f", amount.negative? ? "-" : "", amount.abs / 1000.0)
      end
  end
end
