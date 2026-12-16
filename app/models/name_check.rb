# Shared duplicate-name check for account/category/group naming (#403).
# [engineering] Comparison is trimmed and case-insensitive, scoped to rows that
# are not deleted. Closed accounts and hidden categories count as conflicts.
# Payment categories and internal categories are excluded from category checks.
# A row that is not changing its own name is excluded by id.
module NameCheck
  def self.conflict?(relation, name:, except_id: nil)
    cleaned = name.to_s.strip
    return false if cleaned.empty?

    scope = relation.not_deleted.where("LOWER(name) = LOWER(?)", cleaned)
    scope = scope.where.not(id: except_id) if except_id
    scope.exists?
  end
end
