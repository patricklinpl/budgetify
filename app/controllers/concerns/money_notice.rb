# A notice that states amounts (#59 VIEW-05). The flash holds the plain
# sentence and, beside it, its parts, so the page can mark each amount as money
# for Hide Amounts (DataTableHelper#money_message). Markup cannot ride in the
# flash itself: it comes back from the session as an ordinary string.
module MoneyNotice
  private
    def redirect_with_money_notice(path, *parts)
      flash[:notice_parts] = parts
      redirect_to path, notice: parts.map { |part| part.is_a?(Hash) ? part["money"] : part }.join
    end
end
