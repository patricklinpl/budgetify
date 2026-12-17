# Serializes a CategoryGroup (spec: CategoryGroup schema), optionally with
# its embedded categories (spec: CategoryGroupWithCategories).
class CategoryGroupSerializer
  # `funding` is an optional CreditCardFunding shared by a caller that renders
  # several groups in one read (see CategorySerializer).
  def self.as_json(group, categories: nil, month: nil, funding: nil)
    data = {
      id: group.public_id,
      name: group.name,
      hidden: group.hidden,
      internal: group.internal,
      deleted: group.deleted
    }
    data[:categories] = categories.map { |category| CategorySerializer.as_json(category, month: month, funding: funding) } unless categories.nil?
    data
  end
end
