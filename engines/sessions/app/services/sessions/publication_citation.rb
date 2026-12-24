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
      return build_citation(values) if template.blank?

      cleanup_citation(template.gsub(PLACEHOLDER) { values[Regexp.last_match(1).downcase].to_s })
    end

    private

    def values_by_code
      @field.children.each_with_object({}) do |child, hash|
        next if child.file? || child.action?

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

    def build_citation(values)
      journal = values['source'].presence || values['journal'].presence || values['booktitle'].presence || values['journaltitle'].presence
      author = values['author'].to_s.strip
      title = values['title'].to_s.strip
      year = values['year'].to_s.strip
      volume = values['volume'].to_s.strip
      number = values['number'].to_s.strip
      pages = values['pages'].to_s.strip
      publisher = values['publisher'].to_s.strip
      address = values['address'].to_s.strip
      doi = values['doi'].to_s.strip
      url = values['url'].to_s.strip

      sentences = []
      head = [author.present? ? (author.end_with?('.') ? author : "#{author}.") : nil, title.presence].compact.join(' ')
      head = "#{head} // #{journal}" if journal.present? && head.present?
      sentences << head if head.present?

      details = []
      details << year if year.present?
      volume_and_number = if volume.present? && number.present?
                            "Т. #{volume}, № #{number}"
                          elsif volume.present?
                            "Т. #{volume}"
                          elsif number.present?
                            "№ #{number}"
                          end
      details << volume_and_number if volume_and_number.present?
      details << "С. #{pages}" if pages.present?
      sentences << details.join('. ') if details.any?

      publication = [address.presence, publisher.presence].compact.join(': ')
      sentences << publication if publication.present?
      sentences << "DOI: #{doi}" if doi.present?
      sentences << url if url.present?
      result = sentences.join('. ').squish
      result = "#{result}." if result.present? && !result.end_with?('.')
      result
    end

    def cleanup_citation(text)
      result = text.to_s.squish
      result.gsub!(/\s*\/\/\s*(?=[.,;]|$)/, '')
      result.gsub!(/\bТ\.\s*(?=[.,;]|$)/, '')
      result.gsub!(/,\s*№\s*(?=[.,;]|$)/, '')
      result.gsub!(/\b№\s*(?=[.,;]|$)/, '')
      result.gsub!(/\bС\.\s*(?=[.,;]|$)/, '')
      result.gsub!(/\s+([.,;])/, '\1')
      result.gsub!(/([.,;])(?:\s*\1)+/, '\1')
      result.gsub!(/\.\s*\./, '.')
      result.gsub!(/\s{2,}/, ' ')
      result.strip
    end
  end
end
