# frozen_string_literal: true

module Sessions
  class SurveyFieldOption < ApplicationRecord
    self.table_name = 'sessions_survey_field_options'

    translates :name

    belongs_to :field, class_name: 'Sessions::SurveyField', foreign_key: :survey_field_id
    validates :field, presence: true
    validates_translated :name, presence: true
    validates :code, uniqueness: { scope: :survey_field_id }, allow_blank: true

    scope :active, -> { where(active: true) }
    scope :ordered, -> { order(:position, :id) }

    def to_s
      name
    end
  end
end
