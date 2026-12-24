# frozen_string_literal: true

module Sessions
  class SurveyItemValue < ApplicationRecord
    self.table_name = 'sessions_survey_item_values'

    belongs_to :item, class_name: 'Sessions::SurveyItem', foreign_key: :survey_item_id, inverse_of: :values
    belongs_to :field, class_name: 'Sessions::SurveyField', foreign_key: :survey_field_id
    belongs_to :reference, polymorphic: true, optional: true
    has_one :attachment, class_name: 'Sessions::SurveyAttachment', foreign_key: :survey_item_value_id,
                         dependent: :destroy, inverse_of: :item_value

    delegate :user, to: :item, allow_nil: true
    attr_accessor :condition_active, :condition_required

    validates :field, presence: true
    validate :field_belongs_to_item_card
    validate :presence_validator
    validate :inclusion_validator
    validate :regexp_matcher
    validate :number_validator
    validate :ranking_validator
    validate :link_validator
    validate :doi_validator

    serialize :value

    def value
      multiple_values? ? Array(self[:value]).select(&:present?) : self[:value]
    end

    def multiple_values?
      field.present? && field.kind.in?(%w[mselect uselect aselect])
    end

    def allowed_values
      field&.localized_collection_values || []
    end

    def ranking_position
      return reference if reference.is_a?(Sessions::SurveyFieldOption)

      field&.option_for_answer(value) if field&.ranking?
    end

    private

    def field_belongs_to_item_card
      return unless field && item

      return if field.survey_id == item.field.survey_id && field.parent_id == item.survey_field_id

      errors.add(:field,
                 'does not belong to the card')
    end

    def condition_inactive?
      condition_active == false
    end

    def required_for_validation?
      condition_required.nil? ? field&.required? : condition_required
    end

    def presence_validator
      return if condition_inactive?
      return unless required_for_validation?

      if field.kind == 'file'
        unless attachment&.file&.present?
          errors.add(:base,
                     I18n.t('sessions.survey_item_value.required_file',
                            name: field.name))
        end
      elsif field.kind == 'ranking'
        unless reference.present?
          errors.add(:base,
                     I18n.t('sessions.survey_item_value.required_field', name: field.name))
        end
      elsif value.blank?
        errors.add(:base, I18n.t('sessions.survey_item_value.required_field', name: field.name))
      end
    end

    def inclusion_validator
      return if condition_inactive?
      return unless field && %w[select radio mselect].include?(field.kind)
      return if field.allow_custom?
      return unless field.strict_collection?

      valid = if multiple_values?
                value.all? { |v| option_allowed?(v) }
              else
                option_allowed?(value)
              end
      errors.add(:base, I18n.t('sessions.survey_item_value.invalid_value', name: field.name)) unless valid
    end

    def option_allowed?(candidate)
      return true if candidate.blank?

      allowed_values.include?(candidate.to_s) ||
        field.options.any? { |option| option.code.to_s == candidate.to_s }
    end

    def regexp_matcher
      return if condition_inactive? || field.blank? || field.regexp.blank?

      rexp = Regexp.new(field.regexp)
      values = multiple_values? ? value : [value]
      values.compact.each do |v|
        next if v.to_s.match?(rexp)

        errors.add(:base, I18n.t('sessions.survey_item_value.regexp', name: field.name))
        break
      end
    end

    def number_validator
      return if condition_inactive? || field.blank? || !%w[number scientometrics].include?(field.kind)

      values = multiple_values? ? value : [value]
      values.compact.each do |v|
        next if v.to_s.blank? || v.to_f >= 0

        errors.add(:base, I18n.t('sessions.survey_item_value.non_negative', name: field.name))
        break
      end
    end

    def ranking_validator
      return if condition_inactive?
      return unless field&.kind == 'ranking' && reference.present?

      valid = reference.is_a?(Sessions::SurveyFieldOption) &&
              reference.survey_field_id == field.id
      errors.add(:base, I18n.t('sessions.survey_item_value.invalid_ranking', name: field.name)) unless valid
    end

    def link_validator
      return if condition_inactive?
      return unless field&.kind == 'link' && value.present?

      valid = field.url_prefix.blank? || value.to_s.start_with?(field.url_prefix.to_s)
      valid &&= value.to_s.match?(Regexp.new(field.regexp)) if field.regexp.present?
      errors.add(:base, I18n.t('sessions.survey_item_value.invalid_link', name: field.name)) unless valid
    rescue RegexpError
      errors.add(:base, I18n.t('sessions.survey_item_value.invalid_link', name: field.name))
    end

    def doi_validator
      return if condition_inactive?
      return unless field&.kind == 'doi' && value.present?

      valid = value.to_s.match?(%r{\A(?:https?://(?:dx\.)?doi\.org/)?10\.\d{4,9}/\S+\z}i)
      errors.add(:base, I18n.t('sessions.survey_item_value.invalid_doi', name: field.name)) unless valid
    end
  end
end
