# Plan sidebar shortcut flag (#65 NAV-01), off for existing accounts.
class AddStarredToAccounts < ActiveRecord::Migration[8.1]
  def change
    add_column :accounts, :starred, :boolean, default: false, null: false
  end
end
