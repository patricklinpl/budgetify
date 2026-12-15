class CreatePlanMonthNotes < ActiveRecord::Migration[8.1]
  def change
    create_table :plan_month_notes do |t|
      t.references :budget, null: false, foreign_key: true, index: false
      t.date :month, null: false
      t.text :body, null: false
      t.timestamps
      t.index [ :budget_id, :month ], unique: true
    end
  end
end
