class AddEscrowToAccounts < ActiveRecord::Migration[8.1]
  def change
    add_column :accounts, :escrow, :bigint
  end
end
