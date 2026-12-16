module Users
  # How the register editor and the schedule editor read and write the Payee
  # text of a transfer (#402), in one place so the two cannot disagree. The
  # controller provides @budget, @account and #payee_record: the posted or
  # scheduled row being edited, or nil for a new one.
  module TransferPayeeText
    extend ActiveSupport::Concern

    TRANSFER_PREFIX = "To/From ".freeze
    # #402 [reference] a transfer to a loan is shown and offered as
    # "Payment: <loan name>". The stored transfer payee keeps its name, and
    # "To/From <loan name>" keeps working when typed or sent.
    PAYMENT_PREFIX = "Payment: ".freeze

    included do
      helper_method :transfer_accounts, :transfer_label, :transfer_labels
    end

    private
      # What the edit form shows in the Payee field for this row.
      def shown_payee(record)
        record.transfer_account ? transfer_label(record.transfer_account).strip : record.payee&.name.to_s
      end

      # [engineering] Text the user did not change is never looked up again: the
      # row keeps its payee and its transfer account exactly. A name can be
      # shared, padded, closed, or an ordinary payee that reads "Payment: <loan>".
      # Submitted text arrives stripped.
      def payee_kept?(form)
        payee_record.present? && form[:payee] == shown_payee(payee_record).strip
      end

      # A transfer from this register into `target` is a loan payment.
      def payment_target?(target)
        target.loan? && pays_loans?
      end

      # A loan or tracking register cannot make loan payments.
      def pays_loans?
        TransactionWriter::LOAN_PAYMENT_SOURCE_TYPES.include?(@account.type)
      end

      def transfer_label(target)
        "#{payment_target?(target) ? PAYMENT_PREFIX : TRANSFER_PREFIX}#{target.name}"
      end

      def transfer_accounts
        # Only open accounts can receive a transfer; closed ones are not offered.
        @transfer_accounts ||= @budget.accounts.not_deleted.where(closed: false).where.not(id: @account.id).order(:name).to_a
      end

      # The labels that turn typed text into a transfer, with what the Category
      # field then shows. An ordinary row's own payee text is left out: saving
      # it unchanged keeps the row ordinary, so its category stays editable.
      # A transfer row's own account is always in, even when closed, deleted
      # or sharing its name: saving its text unchanged keeps the transfer. This
      # is that row's form only; a shared name stays out for every other row.
      def transfer_labels
        current = payee_record&.transfer_account
        own = payee_record && current.nil? ? payee_record.payee&.name.to_s.strip : nil
        labels = transfer_accounts.group_by { |account| account.name.downcase }.values.select(&:one?).flatten
          .to_h { |account| [ transfer_label(account), transfer_category_label(account) ] }
          .reject { |label, _| own&.casecmp?(label.strip) }
        return labels unless current

        # Stripped, as the page script compares it.
        kept = shown_payee(payee_record)
        labels.reject { |label, _| label.strip.casecmp?(kept) }.merge(kept => transfer_category_label(current))
      end

      # The one reading of payee text: its prefix, in any letter case and with
      # or without a space after it, and the name that follows. nil without a prefix.
      def split_payee(text)
        prefix = [ TRANSFER_PREFIX, PAYMENT_PREFIX ].find { |candidate| text.downcase.start_with?(candidate.strip.downcase) }
        [ prefix, trim_name(text[prefix.strip.length..]) ] if prefix
      end

      def trim_name(name)
        name.gsub(/\A[[:space:]]+|[[:space:]]+\z/, "")
      end

      def payee_prefix(text)
        split_payee(text)&.first
      end

      def names_account?(account, text)
        name = split_payee(text)&.last
        name.present? && trim_name(account.name).downcase == name.downcase
      end

      def transfer_matches(text)
        prefix = payee_prefix(text)
        return [] unless prefix

        matches = transfer_accounts.select { |account| names_account?(account, text) }
        # "Payment:" names a loan only.
        matches = matches.select(&:loan?) if prefix == PAYMENT_PREFIX
        # Editing keeps an existing transfer's current target valid even after
        # that account was closed; only choosing a newly closed account is refused.
        current = payee_record&.transfer_account
        matches = [ current ] if matches.empty? && current && names_account?(current, text) && (prefix == TRANSFER_PREFIX || current.loan?)
        matches
      end

      # The account the text transfers to, or nil for an ordinary payee.
      def transfer_target(text)
        matches = transfer_matches(text)
        return unless matches.one?

        matches.first if payee_prefix(text) == TRANSFER_PREFIX || payment_target?(matches.first)
      end

      # Why new or changed payee text cannot be saved. "To/From" must name one
      # account, and so must "Payment:" once it names a loan of this plan, open
      # or closed, on a register that can pay a loan; other "Payment:" text is
      # an ordinary payee. A row that is a transfer now never becomes one this
      # way (a typo, or a loan renamed since the form was opened): its
      # "Payment:" text must lead to a loan payment.
      def transfer_errors(text)
        prefix = payee_prefix(text)
        return [] unless prefix

        linked = payee_record&.transfer_account.present?
        if prefix == PAYMENT_PREFIX && !linked
          return [] unless pays_loans?
          return [] if @budget.accounts.not_deleted.where(type: Account::LOAN_TYPES).none? { |loan| names_account?(loan, text) }
        end

        matches = transfer_matches(text)
        if matches.many?
          [ "More than one open account has that name, so the transfer would be ambiguous. Rename one of the accounts first." ]
        elsif matches.empty? || (linked && !transfer_target(text))
          [ "There is no other open account with that name. Choose a To/From entry from the list." ]
        else
          []
        end
      end
  end
end
