# frozen_string_literal: true

module Sessions
  class BibtexParser
    Entry = Struct.new(:entry_type, :key, :fields, keyword_init: true)

    attr_reader :errors

    def initialize(text = nil)
      @text = normalize_text(text)
      @errors = []
    end

    def parse
      @errors = []
      return [] if @text.blank?

      require 'bibtex'
      bibliography = BibTeX.parse(@text)
      bibliography.map do |entry|
        fields = {}
        entry.fields.each do |key, value|
          fields[key.to_s.downcase] = normalize_text(value)
        end
        Entry.new(entry_type: entry.type.to_s.downcase, key: entry.key.to_s, fields: fields)
      end
    rescue StandardError => e
      Rails.logger.warn("BibTeX parse error: #{e.message}")
      @errors << e.message
      []
    end

    def parse_file(path)
      @text = normalize_text(File.binread(path))
      parse
    end

    private

    def normalize_text(value)
      value.to_s.dup.force_encoding(Encoding::UTF_8).scrub
    end
  end
end
