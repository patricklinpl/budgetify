class CreatePlanSubmissions < ActiveRecord::Migration[8.1]
  def change
    create_table :plan_submissions do |t|
      t.string :nonce, null: false, index: { unique: true }
      t.string :name_digest, null: false
      t.string :result_public_id
    end
  end
end
