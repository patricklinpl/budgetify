# #65 FLAG-01: the six flag names are editable and "the renamed label remains
# available" across the plan [reference, captured 2026-12-05]. Scope across plans
# is unverified, so [engineering] the names are stored on the plan: a JSON map of
# color to custom name. An absent key means the default color name.
class AddFlagNamesToBudgets < ActiveRecord::Migration[8.0]
  def change
    add_column :budgets, :flag_names, :json, default: {}, null: false
  end
end
