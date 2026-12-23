# frozen_string_literal: true

module Sessions
  class SurveyDuplicator
    def initialize(template, target)
      @template = template
      @target = target
    end

    def call!
      section_map = copy_sections
      copy_fields(@template.root_fields.includes(:options), nil, section_map)
      @target.save!
      @target
    end

    private

    def copy_sections
      section_map = {}
      @template.sections.ordered.each do |section|
        new_section = @target.sections.create!(
          parent_id: section.parent_id ? section_map[section.parent_id] : nil,
          position: section.position, code: section.code,
          name_ru: section.name_ru, name_en: section.name_en,
          description_ru: section.description_ru, description_en: section.description_en
        )
        section_map[section.id] = new_section.id
      end
      section_map
    end

    def copy_fields(fields, parent, section_map)
      fields.each do |field|
        attrs = field.attributes.except('id', 'survey_id', 'parent_id', 'section_id', 'created_at', 'updated_at')
        attrs['section_id'] = field.section_id ? section_map[field.section_id] : nil if field.parent_id.nil?
        new_field = @target.fields.create!(attrs.merge('parent_id' => parent&.id))
        field.options.each do |option|
          new_field.options.create!(option.attributes.except('id', 'survey_field_id', 'created_at', 'updated_at'))
        end
        copy_fields(field.children.includes(:options).ordered, new_field, section_map) if field.cards?
      end
    end
  end
end
