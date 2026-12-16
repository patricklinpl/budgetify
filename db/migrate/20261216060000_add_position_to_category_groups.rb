# Grid order for category groups (#56 CAT-01): creation order by default, and a
# group created from the plan toolbar is placed at the top of the plan, as the
# reference does [reference].
class AddPositionToCategoryGroups < ActiveRecord::Migration[8.1]
  def change
    add_column :category_groups, :position, :integer
    up_only { execute "UPDATE category_groups SET position = id" }
  end
end
