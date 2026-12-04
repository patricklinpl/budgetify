class AddLoanActivityToTransactions < ActiveRecord::Migration[8.1]
  def change
    add_column :transactions, :loan_kind, :string
    add_column :transactions, :loan_request_id, :string
    add_index :transactions, [ :account_id, :loan_request_id ], unique: true, where: "loan_request_id IS NOT NULL",
      name: "index_transactions_on_account_and_loan_request"
  end
end
