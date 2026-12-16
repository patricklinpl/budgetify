# The one duplicate-name comparison for the app's account, category and
# category group forms (#403). These are form checks only: the v1 API and
# Fresh Start write through the models and still accept duplicates, because
# what YNAB's API does with them is [unverified].
#
# [engineering] Names are compared trimmed and ignoring letter case, against
# rows that are not deleted. Closed accounts and hidden categories count. The
# recording only shows exact duplicates; case, spaces, closed, hidden and
# deleted rows are [unverified] in YNAB.
module NameCheck
  # relation: the rows the name must be unique among. record: the row being
  # edited, if any. Keeping its own name is never a conflict, so a plan that
  # already holds duplicates can still save either row.
  def self.taken?(relation, name, record: nil)
    wanted = key(name)
    return false if wanted.empty?
    return false if record && key(record.name) == wanted

    relation = relation.not_deleted
    relation = relation.where.not(id: record.id) if record
    # Compared in Ruby: SQLite's LOWER() only folds ASCII.
    relation.pluck(:name).any? { |other| key(other) == wanted }
  end

  # [engineering] payment categories and internal categories are not checked.
  def self.category_taken?(group, name, record: nil)
    taken?(group.categories.where(internal: false, payment_account_id: nil), name, record: record)
  end

  def self.key(name)
    name.to_s.strip.downcase(:fold)
  end
end
