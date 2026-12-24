module Users
  module ReflectCategoryFilters
    private
      def set_category_filters(ignore_unknown_only: false)
        @category_options = PlanOrder.categories(
          @budget.categories.not_deleted.where(internal: false, payment_account_id: nil)
        )
        selected = @category_options.where(public_id: Array(params[:categories])).to_a
        # Keep legacy Breakdown links with only stale IDs unfiltered. A picker
        # submission always has filtered=1, even if all its choices disappeared.
        supplied = params[:categories].present? && (!ignore_unknown_only || selected.any?)
        # [reference, capture 2026-12-04] "Uncategorized Transactions" is checked by
        # default under All Categories. A submitted picker carries filtered=1 so an
        # empty selection means nothing is selected, not everything.
        filtered = params[:filtered] == "1" || supplied
        @category_filter = filtered ? selected : @category_options.to_a
        @include_uncategorized = filtered ? params[:uncategorized] == "1" : true
        @all_categories = @category_filter.size == @category_options.size && @include_uncategorized
      end
  end
end
