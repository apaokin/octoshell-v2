# frozen_string_literal: true

module Sessions
  class SurveySection < ApplicationRecord
    self.table_name = 'sessions_survey_sections'

    translates :name, :description

    belongs_to :survey, class_name: 'Sessions::Survey'
    belongs_to :parent, class_name: 'Sessions::SurveySection', optional: true
    has_many :children, class_name: 'Sessions::SurveySection', foreign_key: :parent_id, dependent: :destroy
    has_many :fields, class_name: 'Sessions::SurveyField', foreign_key: :section_id, dependent: :nullify

    validates :survey_id, presence: true
    validates_translated :name, presence: true
    validates :code, uniqueness: { scope: :survey_id }, allow_blank: true
    validate :parent_belongs_to_same_survey
    validate :no_cycles

    scope :ordered, -> { order(:position, :id) }

    before_validation :inherit_survey_from_parent

    def to_s
      name
    end

    private

    def inherit_survey_from_parent
      self.survey_id ||= parent.survey_id if parent.present?
    end

    def parent_belongs_to_same_survey
      return if parent.blank?

      errors.add(:parent, 'must belong to the same survey') if parent.survey_id != survey_id
    end

    def no_cycles
      return if parent.blank?

      node = parent
      seen = [id].compact
      while node
        errors.add(:parent, 'creates a cycle') and break if seen.include?(node.id)

        seen << node.id
        node = node.parent
      end
    end
  end
end
