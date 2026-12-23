module Sessions
  class BibtexPreview
    def initialize(field, text)
      @field = field
      @text = text.to_s
    end

    def to_h
      parser = Sessions::BibtexParser.new(@text)
      entries = parser.parse
      mapper = Sessions::BibtexMapper.new(@field)
      {
        entries: entries.map do |entry|
          {
            entry_type: entry.entry_type,
            key: entry.key,
            values: mapper.map(entry),
            raw_bibtex: mapper.raw_bibtex(entry)
          }
        end,
        errors: parser.errors
      }
    end
  end
end
