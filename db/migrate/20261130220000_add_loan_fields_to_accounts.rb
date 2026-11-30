class AddLoanFieldsToAccounts < ActiveRecord::Migration[8.1]
  def change
    add_column :accounts, :interest_rate, :decimal, precision: 6, scale: 3
    add_column :accounts, :minimum_payment, :bigint
    add_column :accounts, :paired_category_id, :integer
  end
end
