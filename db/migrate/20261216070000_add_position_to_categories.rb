# Grid order inside a group (#56 CAT-01): creation order by default, and a
# category created from the group's Add Category (+) dialog is placed at the
# top of its group, as the reference does [reference].
class AddPositionToCategories < ActiveRecord::Migration[8.1]
  def change
    add_column :categories, :position, :integer
    up_only { execute "UPDATE categories SET position = id" }
  end
end
