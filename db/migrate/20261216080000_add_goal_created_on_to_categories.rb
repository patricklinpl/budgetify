# The day a weekly target starts counting its weekdays (#401). Existing rows
# stay null, which counts every due weekday in the month. [engineering]
class AddGoalCreatedOnToCategories < ActiveRecord::Migration[8.1]
  def change
    add_column :categories, :goal_created_on, :date
  end
end
