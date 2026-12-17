# The plan's Expected Income note (#413): one amount per plan in milliunits,
# shown in every current month. 0 means none is set. [reference] the recorded
# write has the plan and the amount, no month; [engineering] the model keeps it
# at 0 or more.
class AddExpectedIncomeToBudgets < ActiveRecord::Migration[8.1]
  def change
    add_column :budgets, :expected_income, :integer, default: 0, null: false
  end
end
