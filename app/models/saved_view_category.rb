class SavedViewCategory < ApplicationRecord
  belongs_to :saved_view
  belongs_to :category
end
