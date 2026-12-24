class ApplicationController < ActionController::Base
  include Authentication
  include UndoTracking
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  # Nested browser routes share this parent key, even when the child
  # controller loads its own records independently.
  before_action :require_accessible_budget

  private
    def require_accessible_budget
      public_id = request.path_parameters[:budget_public_id]
      return unless public_id

      raise ActiveRecord::RecordNotFound unless Current.user.budgets.not_deleted.exists?(public_id: public_id)
    end
end
