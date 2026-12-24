# frozen_string_literal: true

module Sessions
  class BibtexMapper
    ALIASES = {
      'authors' => %w[author editor],
      'author' => %w[author editor],
      'source' => %w[journal booktitle journaltitle],
      'journal' => %w[journal booktitle journaltitle],
      'booktitle' => %w[booktitle journal],
      'date' => %w[year date],
      'issue' => %w[number issue],
      'address' => %w[address location],
      'pages' => ['pages'],
      'publisher' => %w[publisher institution school organization],
      'doi' => ['doi'],
      'url' => %w[url howpublished],
      'istina_url' => %w[url howpublished],
      'abstract' => %w[abstract abstractnote]
    }.freeze
    TYPE_ALIASES = {
      'article' => 'journal_article',
      'inproceedings' => 'collection_article',
      'incollection' => 'collection_article',
      'book' => 'monograph'
    }.freeze
    ISTINA_URL = %r{\Ahttps?://istina\.(?:msu\.ru|fnkcrr\.ru)/}i

    def initialize(card_field)
      @card_field = card_field
    end

    def map(entry)
      result = {}
      entry_fields = if entry.is_a?(Sessions::BibtexParser::Entry)
                       entry.fields.transform_keys { |key| key.to_s.downcase }
                     else
                       entry.to_h.transform_keys { |key| key.to_s.downcase }.transform_values(&:to_s)
                     end
      entry_type = entry.is_a?(Sessions::BibtexParser::Entry) ? entry.entry_type : nil
      structured_codes = %w[author authors title source journal booktitle year volume number issue pages doi url]
      has_structured_fields = @card_field.children.any? do |child|
        structured_codes.include?(child.code.to_s.downcase)
      end
      @card_field.children.each do |child|
        next if child.file? || child.action? || child.code.blank?

        code = child.code.to_s.downcase
        value = entry_fields[code]
        value ||= alias_value(code, entry_fields)
        if value.blank? && code == 'bibliography' && !has_structured_fields
          value = format_bibliography(entry_fields)
        end
        if value.blank? && code == 'publication_type' && entry_type.present?
          mapped_type = TYPE_ALIASES[entry_type.to_s.downcase] || entry_type.to_s.downcase
          option = child.options.detect do |o|
            [option_code_for(o), o.code.to_s, o.name.to_s].include?(mapped_type.to_s)
          end
          option ||= child.options.detect do |o|
            [option_code_for(o), o.code.to_s].include?(entry_type.to_s.downcase)
          end
          value = option&.code if option
        end
        if code == 'istina_url' && value.present? && !value.match?(ISTINA_URL)
          value = nil
        end
        result[child.id] = value if value.present?
      end
      result
    end

    def raw_bibtex(entry)
      fields = entry.is_a?(Sessions::BibtexParser::Entry) ? entry.fields : entry.to_h
      type = entry.is_a?(Sessions::BibtexParser::Entry) ? entry.entry_type : 'misc'
      key = entry.is_a?(Sessions::BibtexParser::Entry) ? entry.key : ''
      "@#{type}{#{key},\n" + fields.map { |k, v| "  #{k} = {#{v}}" }.join(",\n") + "\n}"
    end

    private

    def format_bibliography(fields)
      authors = fields['author'].to_s.gsub(/\s+and\s+/i, ', ')
      title = fields['title'].to_s
      source = fields['journal'].presence || fields['booktitle'].presence || fields['journaltitle'].presence
      year = fields['year'].presence || fields['date'].presence
      volume = fields['volume'].presence
      number = fields['number'].presence || fields['issue'].presence
      pages = fields['pages'].presence
      doi = fields['doi'].presence
      url = fields['url'].presence

      parts = []
      parts << "#{authors}." if authors.present?
      parts << title if title.present?
      parts << "// #{source}" if source.present?
      parts << year if year.present?
      parts << "Т. #{volume}" if volume.present?
      parts << "№ #{number}" if number.present?
      parts << "С. #{pages}" if pages.present?
      parts << "DOI: #{doi}" if doi.present?
      parts << url if url.present?
      parts.join('. ').squish
    end

    def option_code_for(option)
      option.code.presence || option.name
    end

    def alias_value(code, entry_fields)
      Array(ALIASES[code]).each do |candidate|
        return entry_fields[candidate] if entry_fields[candidate].present?
      end
      nil
    end
  end
end
