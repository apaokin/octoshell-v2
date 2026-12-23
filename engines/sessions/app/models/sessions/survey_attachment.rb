# frozen_string_literal: true

module Sessions
  class SurveyAttachment < ApplicationRecord
    self.table_name = 'sessions_survey_attachments'

    belongs_to :item_value, class_name: 'Sessions::SurveyItemValue', foreign_key: :survey_item_value_id,
                            inverse_of: :attachment
    mount_uploader :file, Sessions::SurveyAttachmentUploader

    before_save :set_file_metadata
    validate :file_size_limit

    def allowed_extensions
      settings = item_value&.field&.settings || {}
      Array(settings['allowed_extensions'].presence || %w[pdf doc docx odt rtf txt]).map(&:downcase)
    end

    def max_file_size
      (item_value&.field&.settings&.dig('max_file_size_mb').presence || 20).to_i.megabytes
    end

    private

    def set_file_metadata
      return unless file.present?

      self.original_filename ||= file.filename
      self.content_type ||= file.content_type
      self.file_size ||= file.size
    end

    def file_size_limit
      return unless file.present? && file.size.to_i > max_file_size

      errors.add(:file, I18n.t('sessions.survey_attachment.too_big', size: max_file_size / 1.megabyte))
    end
  end
end
