class ApplicationController < ActionController::Base
  include Authentication
  # Browser requests use the signed-in user's calendar. The v1 controllers
  # inherit directly from ActionController::API and retain the UTC calendar.
  around_action :use_user_calendar
  include UndoTracking
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  private
    def use_user_calendar(&action)
      Time.use_zone(Current.user&.calendar_zone || "UTC", &action)
    end
end
