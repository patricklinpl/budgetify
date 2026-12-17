# Undo and Redo of one payee renaming rule edit (#417): adding, changing or
# removing a rule is one "payee_rule" step.
#
# [engineering] The step stores the rule's image before and after: a rule id
# mapped to { payee_id, operator, text }, or to nil when the rule does not
# exist. Applying a step first checks that every rule in the image it moves
# from is exactly as the step left it, and refuses with nothing changed if not.
# Then each rule is created, updated or removed to match the other image. A
# removed rule comes back under its old id, so a later step still finds it.
module UndoPayeeRule
  FIELDS = %w[payee_id operator text].freeze
  STALE = "Nothing was changed: the renaming rule was changed after that step, so it cannot be applied safely.".freeze

  # Image of the rules with these ids as they are now.
  def self.image(rule_ids)
    live = PayeeRenameRule.where(id: rule_ids).index_by(&:id)
    { "rules" => rule_ids.to_h { |id| [ id.to_s, live[id]&.attributes&.slice(*FIELDS) ] } }
  end

  def self.image_of(rule) = { "rules" => { rule.id.to_s => rule.attributes.slice(*FIELDS) } }

  def self.absent_image(rule_id) = { "rules" => { rule_id.to_s => nil } }

  def self.replay!(budget, from, to)
    ids = from.fetch("rules").keys.map(&:to_i)
    live = PayeeRenameRule.where(id: ids).index_by(&:id)
    from.fetch("rules").each do |id, image|
      rule = live[id.to_i]
      raise UndoHistory::Refused, STALE unless image.nil? ? rule.nil? : rule && rule.attributes.slice(*FIELDS) == image
    end
    wanted = to.fetch("rules")
    payee_ids = wanted.values.compact.map { |image| image["payee_id"] }
    raise UndoHistory::Refused, STALE if budget.payees.not_deleted.where(id: payee_ids).count != payee_ids.uniq.size

    wanted.each do |id, image|
      rule = live[id.to_i]
      if image.nil?
        rule&.destroy!
      elsif rule
        rule.update!(image)
      else
        PayeeRenameRule.new(image.merge("id" => id.to_i)).save!
      end
    end
  rescue ActiveRecord::RecordInvalid => e
    raise UndoHistory::Refused, "Nothing was changed: #{e.record.errors.full_messages.to_sentence.downcase_first}."
  end
end
