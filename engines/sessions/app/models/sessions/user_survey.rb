# frozen_string_literal: true

# == Schema Information
#
# Table name: sessions_user_surveys
#
#  id         :integer          not null, primary key
#  state      :string(255)
#  created_at :datetime
#  updated_at :datetime
#  project_id :integer
#  session_id :integer
#  survey_id  :integer
#  user_id    :integer
#
# Indexes
#
#  index_sessions_user_surveys_on_project_id                (project_id)
#  index_sessions_user_surveys_on_session_id                (session_id)
#  index_sessions_user_surveys_on_session_id_and_survey_id  (session_id,survey_id)
#  index_sessions_user_surveys_on_user_id                   (user_id)
#

# Опрос, который заполняет пользователь
module Sessions
  class UserSurvey < ApplicationRecord
    belongs_to :session
    belongs_to :user, class_name: Sessions.user_class.to_s, inverse_of: :surveys
    belongs_to :survey
    belongs_to :project, class_name: 'Core::Project'

    has_many :values, class_name: 'Sessions::SurveyValue', dependent: :destroy
    has_many :survey_items, -> { ordered }, class_name: 'Sessions::SurveyItem', dependent: :destroy,
                                            inverse_of: :user_survey

    include AASM
    include ::AASM_Additions
    aasm :state, column: 'state' do
      state :pending, initial: true
      state :filling
      state :submitted
      state :exceeded # not submitted and then postdated
      state :postfilling # filling after postdate
      state :postdated # submitted after postdate

      event :accept do
        transitions from: :pending, to: :filling, after: :fill_fields
      end

      event :submit do
        transitions from: :filling, to: :submitted
        transitions from: :postfilling, to: :postdated
      end

      event :edit do
        transitions from: :submitted, to: :filling
        transitions from: :exceeded, to: :postfilling, after: :fill_fields
        transitions from: :postfilling, to: :postfilling, after: :fill_fields
        transitions from: :postdated, to: :postfilling
      end

      event :postdate, after_commit: :block_user do
        transitions from: %i[pending filling], to: :exceeded
      end
    end

    def to_s
      survey.name
    end

    def fill_fields
      survey.root_fields.includes(:options).each do |field|
        next if field.cards?

        values.find_or_create_by!(field: field)
      end
    end

    def block_user
      Sessions::MailerWorker.perform_async(:user_postdated_survey_and_blocked, id)
      user.block! unless user.closed? # TODO: block-close do blocked state
    end

    def fill_values(fields, confirm_missing: true)
      Sessions::SurveyResponse.new(self, fields, confirm_missing: confirm_missing).save
    end

    def fill_values_and_submit(fields, confirm_missing: true)
      transaction do
        (fill_values(fields, confirm_missing: confirm_missing) && submit) || raise(ActiveRecord::Rollback)
      end
    end

    def items_for(field)
      survey_items.select do |item|
        item.survey_field_id == field.id
      end.sort_by { |item| [item.position.to_i, item.id.to_i] }
    end

    def value_for(field)
      values.detect { |v| v.survey_field_id == field.id }
    end

    def save_as_file(format)
      path = "/tmp/user_survey-#{SecureRandom.hex(4)}.#{format}"
      File.open(path, 'wb') do |f|
        f.write send("to_#{format}")
      end
      path
    end

    def as_json(_options = nil)
      {
        user_name: user.full_name,
        user_id: user.id,
        values: values.map do |value|
          {
            field: {
              name: value.field.name,
              kind: value.field.kind,
              collection: value.field.localized_collection_values
            },
            value: value.value
          }
        end,
        items: survey_items.map do |item|
          {
            field_id: item.survey_field_id,
            citation: item.citation,
            values: item.values.map do |value|
              {
                field: value.field.name,
                code: value.field.code,
                value: value.value
              }
            end
          }
        end
      }
    end

    def to_html
      ApplicationController.render(template: 'sessions/user_surveys/export',
                                   assigns: { us: self }, layout: false)
    end
  end
end
