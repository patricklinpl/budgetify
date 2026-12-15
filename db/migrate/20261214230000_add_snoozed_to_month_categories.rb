# #58 TARGET-02: a snoozed target is per category per month (current month
# only; it does not carry into the next month).
class AddSnoozedToMonthCategories < ActiveRecord::Migration[8.0]
  def change
    add_column :month_categories, :snoozed, :boolean, default: false, null: false
  end
end
