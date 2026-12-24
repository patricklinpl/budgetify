module Users
  # A stored transfer payee name is not the editor's explicit To/From choice.
  module ScheduledPayeeText
    TRANSFER_NAME = "Choose To/From and the account name to schedule a transfer, or enter a different payee.".freeze

    SPLIT_TRANSFER = "A split scheduled transaction can't be a transfer. To move money to another account, give a split row the To/From payee instead.".freeze

    private
      def scheduled_named_payee(text, current: nil)
        return if text.blank?

        check_scheduled_payee!(@budget.payees.not_deleted.named(text).first, current: current)
      end

      def check_scheduled_payee!(payee, current: nil)
        return payee unless payee&.transfer_payee?
        return payee if current&.persisted? && !current.split? &&
          current.payee_id == payee.id && current.transfer_account_id == payee.transfer_account_id

        raise TransactionWriter::Invalid, current&.split? ? SPLIT_TRANSFER : TRANSFER_NAME
      end
  end
end
