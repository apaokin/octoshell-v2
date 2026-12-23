# frozen_string_literal: true

module Sessions
  class PublicationCitation
    PLACEHOLDER = /%\{([a-z0-9_]+)\}/i

    def initialize(field, item)
      @field = field
      @item = item
    end

    def generate
      values = values_by_code
      manual = values['bibliography']
      return manual.to_s.squish if manual.present?

      template = template_for(values)
      return default_template(values) if template.blank?

      result = template.gsub(PLACEHOLDER) { values[Regexp.last_match(1).downcase].to_s }
      result.squish
    end

    private

    def values_by_code
      @field.children.each_with_object({}) do |child, hash|
        next if child.file?

        value = @item.values.detect { |v| v.survey_field_id == child.id }
        next unless value

        key = child.code.presence || "field_#{child.id}"
        hash[key.downcase] = display_value(child, value)
      end
    end

    def display_value(child, value)
      if child.ranking?
        value.ranking_position&.name.to_s
      elsif %w[select radio mselect].include?(child.kind)
        Array(value.value).map { |v| child.option_label_for_answer(v) }.compact.join(', ')
      elsif value.value.is_a?(Array)
        value.value.reject(&:blank?).join(', ')
      else
        value.value.to_s
      end
    end

    def template_for(values)
      templates = @field.settings.to_h['citation_templates'].to_h
      type_field = @field.children.detect { |c| c.code.to_s.downcase == 'publication_type' }
      type_value = type_field ? values[type_field.code.to_s.downcase] : nil
      candidates = []
      unless templates.empty?
        candidates << templates.dig('by_type', type_value, localized_locale)
        candidates << templates.dig('by_type', type_value, I18n.locale.to_s)
        candidates << templates[I18n.locale.to_s]
        candidates << templates['default']
      end
      candidates.compact.find(&:present?)
    end

    def localized_locale
      I18n.locale.to_s
    end

    def default_template(values)
      journal = values['journal'].presence || values['booktitle'].presence
      parts = []
      parts << [values['author'], '. '].compact.join if values['author'].present?
      parts << values['title'].to_s if values['title'].present?
      if journal.present?
        parts << " // #{journal}"
        parts << ". #{values['year']}" if values['year'].present?
      elsif values['year'].present?
        parts << ". #{values['year']}"
      end
      parts << ". Т. #{values['volume']}" if values['volume'].present?
      parts << ", № #{values['number']}" if values['number'].present?
      parts << ". С. #{values['pages']}" if values['pages'].present?
      parts.join.squish
    end
  end
end
