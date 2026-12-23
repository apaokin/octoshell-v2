# frozen_string_literal: true

module Sessions
  class SurveyItem < ApplicationRecord
    self.table_name = 'sessions_survey_items'

    belongs_to :user_survey, class_name: 'Sessions::UserSurvey'
    belongs_to :field, class_name: 'Sessions::SurveyField', foreign_key: :survey_field_id
    has_many :values, class_name: 'Sessions::SurveyItemValue', foreign_key: :survey_item_id,
                      dependent: :destroy, inverse_of: :item

    accepts_nested_attributes_for :values, allow_destroy: true

    validates :user_survey, :field, presence: true
    validate :field_must_be_cards
    validate :field_belongs_to_the_same_survey
    validate :max_items_limit

    scope :ordered, -> { order(:position, :id) }

    def value_for(field_or_code)
      field_id = field_or_code.is_a?(Sessions::SurveyField) ? field_or_code.id : nil
      value = values.detect { |v| field_id ? v.survey_field_id == field_id : v.field&.code == field_or_code.to_s }
      value&.value
    end

    def item_value_for(field)
      values.detect { |v| v.survey_field_id == field.id } || values.build(field: field)
    end

    private

    def field_must_be_cards
      errors.add(:field, 'must be a cards field') unless field&.kind == 'cards'
    end

    def field_belongs_to_the_same_survey
      return unless field && user_survey&.survey_id

      errors.add(:field, 'belongs to another survey') if field.survey_id != user_survey.survey_id
    end

    def max_items_limit
      limit = field&.max_values.to_i
      return if limit <= 0 || user_survey.blank? || field.blank?

      siblings = user_survey.survey_items.where(survey_field_id: field.id)
      siblings = siblings.where.not(id: id) if persisted?
      errors.add(:base, I18n.t('sessions.survey_item.max_items', count: limit)) if siblings.count + 1 > limit
    end
  end
end
