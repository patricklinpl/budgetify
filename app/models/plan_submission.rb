# Browser-only receipts. Keep the result's public ID even after deletion so
# an old form can never recreate a plan the user removed.
class PlanSubmission < ApplicationRecord
  class Conflict < StandardError; end

  def self.issue(user, source: nil)
    verifier.generate(SecureRandom.uuid, purpose: purpose(user, source))
  end

  def self.submit(user, token:, name:, source: nil)
    nonce = verifier.verified(token, purpose: purpose(user, source)) if token.is_a?(String)
    raise Conflict unless nonce

    digest = Digest::SHA256.hexdigest(name)
    transaction(requires_new: true) do
      # Claim before reading. Concurrent SQLite writers serialize here, and
      # rollback releases the claim along with the archive and all children.
      claim = insert_all([ { nonce: nonce, name_digest: digest } ], unique_by: :nonce, returning: %w[id])
      receipt = find_by!(nonce: nonce)
      if claim.empty?
        raise Conflict unless receipt.name_digest == digest
        user.budgets.not_deleted.find_by!(public_id: receipt.result_public_id)
      else
        # Recheck access after waiting for the write lock.
        source = user.budgets.not_deleted.find_by!(public_id: source.public_id) if source
        result = yield source
        receipt.update!(result_public_id: result.public_id)
        result
      end
    end
  end

  def self.verifier
    Rails.application.message_verifier(:plan_submission)
  end

  def self.purpose(user, source)
    source ? "fresh_start/#{user.public_id}/#{source.public_id}" : "create/#{user.public_id}"
  end

  private_class_method :verifier, :purpose
end
