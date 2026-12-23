module ReflectHelper
  # The selected Breakdown month travels only in Reflect URLs for this plan.
  # It is not a saved preference and does not filter the other reports.
  def breakdown_return_context(current: nil)
    if current == :breakdown
      month = @start_month.strftime("%Y-%m")
      return {} unless @start_month == @end_month && params[:start] == month && (params[:end].nil? || params[:end] == month)

      return { "breakdown_return" => "#{@budget.public_id}:#{month}" }
    end

    value = params[:breakdown_return]
    return {} unless value.is_a?(String)

    plan, month = value.split(":", 2)
    return {} unless plan == @budget.public_id && month&.match?(/\A\d{4}-(?:0[1-9]|1[0-2])\z/)

    { "breakdown_return" => value }
  end
end
