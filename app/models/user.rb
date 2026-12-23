require "securerandom"

class User < ApplicationRecord
  include KnowledgeCounter

  TIME_ZONES = TZInfo::Timezone.all_identifiers.sort.freeze

  has_secure_password
  has_many :sessions, dependent: :destroy
  has_many :budgets, dependent: :destroy

  normalizes :email_address, with: ->(email) { email.strip.downcase }
  before_validation :assign_public_id, on: :create

  validates :email_address, presence: true, uniqueness: true
  validates :time_zone, inclusion: { in: TIME_ZONES }, allow_nil: true

  # A later login from another device or while travelling should not move
  # midnight for every schedule. Never overwrite an explicit selection.
  def adopt_browser_time_zone(zone)
    return if time_zone || !TIME_ZONES.include?(zone)

    with_lock { update!(time_zone: zone) unless time_zone }
  end

  def calendar_zone
    TIME_ZONES.include?(time_zone) ? time_zone : "UTC"
  end

  # The next value of the user's global knowledge counter. YNAB delta
  # requests (last_knowledge_of_server) on the plans list are evaluated
  # against this counter.
  def next_server_knowledge!(by: 1)
    increment_server_knowledge!(by: by)
  end

  private
    def assign_public_id
      self.public_id ||= SecureRandom.uuid
    end
end
