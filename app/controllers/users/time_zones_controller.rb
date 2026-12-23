module Users
  class TimeZonesController < ApplicationController
    def update
      zone = params[:time_zone]
      if User::TIME_ZONES.include?(zone)
        Current.user.update!(time_zone: zone)
        redirect_to users_budgets_path, status: :see_other, notice: "Time zone saved for all your plans."
      else
        redirect_to users_budgets_path, status: :see_other, alert: "Choose a valid time zone."
      end
    end
  end
end
