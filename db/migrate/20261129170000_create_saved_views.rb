# #59 VIEW-01: a named set of categories that narrows the plan grid. Presentation
# only: a view never changes a category, an amount or an assignment.
class CreateSavedViews < ActiveRecord::Migration[8.1]
  def change
    create_table :saved_views do |t|
      t.references :budget, null: false, foreign_key: true
      t.string :public_id, null: false
      t.string :name, null: false
      t.timestamps
    end
    add_index :saved_views, :public_id, unique: true

    create_table :saved_view_categories do |t|
      t.references :saved_view, null: false, foreign_key: true
      t.references :category, null: false, foreign_key: true
    end
    add_index :saved_view_categories, %i[saved_view_id category_id], unique: true
  end
end
