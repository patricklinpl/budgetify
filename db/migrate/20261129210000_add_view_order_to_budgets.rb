# #59 VIEW-05: the order of the rows in Manage Views (built-in views and custom
# views together), kept per plan as a list of keys. Presentation only.
class AddViewOrderToBudgets < ActiveRecord::Migration[8.1]
  def change
    add_column :budgets, :view_order, :json, null: false, default: []
  end
end
