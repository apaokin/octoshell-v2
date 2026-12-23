# frozen_string_literal: true

module Sessions
  class SurveyResponse
    include ActiveModel::Model

    attr_reader :user_survey, :raw_fields, :confirm_missing

    def initialize(user_survey, fields, confirm_missing: false)
      @user_survey = user_survey
      @raw_fields = normalize_params(fields)
      @confirm_missing = confirm_missing
      user_survey.errors.clear
    end

    def missing_semi_required
      @missing_semi_required ||= begin
        result = []
        root_fields.each do |field|
          if field.cards?
            collect_card_missing(field, result) if field.condition_active?(legacy_lookup)
          elsif field.semi_required? && field.condition_active?(legacy_lookup) &&
                blank_field_value?(legacy_value_for(field))
            result << field.name
          end
        end
        result
      end
    end

    def save
      return false if missing_semi_required.any? && !confirm_missing

      saved = false
      ActiveRecord::Base.transaction do
        clear_errors
        legacy_fields.each do |field|
          save_legacy_field(field)
          raise ActiveRecord::Rollback if user_survey.errors.any?
        end
        card_fields.each do |field|
          save_card_field(field)
          raise ActiveRecord::Rollback if user_survey.errors.any?
        end
        saved = user_survey.errors.empty?
        user_survey.save! if saved
        raise ActiveRecord::Rollback unless saved
      end
      saved
    rescue ActiveRecord::RecordInvalid, ActiveRecord::StatementInvalid => e
      user_survey.errors.add(:base, e.message)
      false
    end

    private

    def normalize_params(value)
      case value
      when ActionController::Parameters
        normalize_params(value.to_unsafe_h)
      when Hash
        value.transform_keys(&:to_s).transform_values { |v| normalize_params(v) }
      when Array
        value.map { |v| normalize_params(v) }
      else
        value
      end
    end

    def root_fields
      @root_fields ||= user_survey.survey.root_fields.includes(:options, children: [:options]).to_a
    end

    def legacy_fields
      root_fields.reject(&:cards?)
    end

    def card_fields
      root_fields.select(&:cards?)
    end

    def field_value_params
      raw_fields.is_a?(Hash) ? raw_fields : {}
    end

    def legacy_value_for(field)
      key = field.id.to_s
      return field_value_params[key] if field_value_params.key?(key)

      user_survey.value_for(field)&.value
    end

    def legacy_lookup
      @legacy_lookup ||= legacy_fields.each_with_object({}) do |field, map|
        next if field.code.blank?

        key = field.id.to_s
        raw = if field_value_params.key?(key)
                clean_answer(field_value_params[key])
              elsif field.condition.present?
                nil
              else
                user_survey.value_for(field)&.value
              end
        map[field.code] = field.condition_answer_values(raw)
      end
    end

    def card_raw(field)
      value = field_value_params[field.id.to_s]
      value.is_a?(Hash) ? value : {}
    end

    def card_items_raw(field)
      items = card_raw(field)['items']
      items.is_a?(Hash) ? items : {}
    end

    def child_raw_value(attrs, child_field)
      values = attrs['values']
      values = {} unless values.is_a?(Hash)
      key = child_field.id.to_s
      return values[key] if values.key?(key)

      file = attrs['files']
      return file[key] if file.is_a?(Hash) && file.key?(key)

      nil
    end

    def blank_field_value?(value)
      return true if value.nil?
      return false if value.respond_to?(:original_filename)
      return value.empty? if value.respond_to?(:empty?)
      return value.to_s.strip.empty? if value.is_a?(String) || value.is_a?(Numeric)

      false
    end

    def uploaded_file?(value)
      value.respond_to?(:original_filename) && value.original_filename.present?
    end

    def collect_card_missing(card_field, result)
      items = card_items_raw(card_field)
      item_attrs_list = items.values
      result << card_field.name if item_attrs_list.empty? && items.blank? && card_field.semi_required?
      item_attrs_list.each_with_index do |attrs, index|
        next if attrs['_destroy'].to_s.in?(%w[1 true])
        next unless attrs.is_a?(Hash)

        lookup = card_condition_lookup(attrs, card_field)
        card_field.children.select(&:semi_required?).each do |child|
          next unless child.condition_active?(lookup)

          value = child_raw_value(attrs, child)
          if child.file?
            existing = existing_item_value(attrs['id'], child)
            has_file = uploaded_file?(value) || (existing&.attachment&.file&.present? && attrs['remove_file'] != '1')
            next if has_file
          end
          if value.nil? && attrs['id'].present?
            value = existing_item_value(attrs['id'], child)&.value
            next unless blank_field_value?(value)
          end
          result << "#{card_field.name} — #{child.name} (#{index + 1})" if blank_field_value?(value)
        end
      end
      return unless card_field.semi_required? && items.empty?

      result << card_field.name unless result.include?(card_field.name)
    end

    def existing_item_value(item_id, field)
      return nil if item_id.blank?

      item = user_survey.survey_items.find_by(id: item_id, survey_field_id: field.parent_id)
      item&.values&.detect { |v| v.survey_field_id == field.id }
    end

    def card_condition_lookup(attrs, card_field)
      card_field.children.each_with_object({}) do |child, map|
        next if child.code.blank? || child.file?

        raw = if attrs['values'].is_a?(Hash)
                clean_answer(child_raw_value(attrs, child))
              elsif attrs['id'].present?
                existing_item_value(attrs['id'], child)&.value
              end
        map[child.code] = child.condition_answer_values(raw)
      end
    end

    def save_legacy_field(field)
      active = field.condition_active?(legacy_lookup)
      required = field.effective_required?(active, legacy_lookup)
      value = active ? clean_answer(legacy_value_for(field)) : nil
      record = user_survey.values.find_or_initialize_by(survey_field_id: field.id)
      record.user_id = user_survey.user_id
      unless active
        record.value = nil
        record.save!(validate: false)
        return
      end
      if field.kind == 'aselect'
        record.update_value(value)
      else
        record.value = value
        record.save!(validate: false)
      end
      if required && !field.required? && blank_field_value?(value)
        user_survey.errors.add(:base, I18n.t('sessions.survey_item_value.required_field', name: field.name))
      end
      return if field.kind == 'aselect'

      unless record.valid?(:update)
        user_survey.errors.add(:base, record.errors.full_messages.to_sentence) if record.errors.any?
      end
    end

    def clean_answer(value)
      if value == '__custom__'
        nil
      elsif value.is_a?(Array)
        value.reject { |v| v.blank? || v == '__custom__' }
      else
        value
      end
    end

    def save_card_field(field)
      return unless field_value_params.key?(field.id.to_s)

      items = card_items_raw(field)
      existing = user_survey.survey_items.where(survey_field_id: field.id).ordered.to_a
      kept_ids = []
      active_items = items.values.select { |attrs| attrs.is_a?(Hash) && !attrs['_destroy'].to_s.in?(%w[1 true]) }
      if field.required? && active_items.empty?
        user_survey.errors.add(:base, I18n.t('sessions.survey_item_value.required_field', name: field.name))
        raise ActiveRecord::Rollback
      end
      items.each_with_index do |(_index, attrs), position|
        next unless attrs.is_a?(Hash)
        next if attrs['_destroy'].to_s.in?(%w[1 true])

        item = nil
        item = existing.detect { |e| e.id.to_s == attrs['id'].to_s } if attrs['id'].present?
        item ||= user_survey.survey_items.build(survey_field_id: field.id)
        item.position = position
        item.field = field
        item.raw_bibtex = attrs['raw_bibtex'] if attrs.key?('raw_bibtex')
        item.save!
        kept_ids << item.id
        save_item_values(item, field, attrs)
        item.reload
        citation = PublicationCitation.new(field, item).generate
        item.update!(citation: citation) if item.citation != citation
        user_survey.errors.add(:base, item.errors.full_messages.to_sentence) if item.errors.any?
        raise ActiveRecord::Rollback if user_survey.errors.any?
      end
      existing.each do |item|
        next if kept_ids.include?(item.id)

        item.destroy!
      end
    end

    def save_item_values(item, card_field, attrs)
      lookup = card_condition_lookup(attrs, card_field)
      card_field.children.each do |child|
        active = child.condition_active?(lookup)
        required = child.effective_required?(active, lookup)
        raw = child_raw_value(attrs, child)
        existing_value = item.values.detect { |v| v.survey_field_id == child.id }
        if child.file?
          save_file_value(item, child, existing_value, attrs, raw, active, required)
          next
        end
        unless active
          if existing_value
            existing_value.value = nil
            existing_value.reference = nil
            existing_value.save!(validate: false)
          end
          next
        end
        next if raw.nil? && existing_value.present? && !attrs['values'].is_a?(Hash)

        value_record = existing_value || item.values.build(survey_field_id: child.id, field: child)
        value_record.field = child
        value_record.condition_active = active
        value_record.condition_required = required
        if child.ranking?
          position = find_ranking_position(child, raw)
          value_record.reference = position
          value_record.value = position&.code
        elsif %w[mselect uselect aselect].include?(child.kind)
          value_record.value = clean_answer(Array(raw))
        else
          value_record.value = clean_answer(raw)
        end
        if !value_record.save && value_record.errors.any?
          user_survey.errors.add(:base, value_record.errors.full_messages.to_sentence)
        end
      end
      item.values.where.not(survey_field_id: card_field.children.map(&:id)).destroy_all
    end

    def save_file_value(item, child, existing_value, attrs, raw, active, required)
      unless active
        if existing_value
          existing_value.attachment&.destroy
          existing_value.value = nil
          existing_value.save!(validate: false)
        end
        return
      end
      value_record = existing_value || item.values.build(survey_field_id: child.id, field: child)
      value_record.field = child
      value_record.condition_active = active
      value_record.condition_required = required
      value_record.value = nil
      value_record.save!(validate: false)
      attachment = value_record.attachment || value_record.build_attachment
      uploaded = raw.is_a?(Hash) ? (raw['file'] || raw) : raw
      uploaded = nil unless uploaded_file?(uploaded)
      if uploaded
        attachment.file = uploaded
        if !attachment.save && attachment.errors.any?
          user_survey.errors.add(:base, attachment.errors.full_messages.to_sentence)
        end
      elsif attrs['remove_file'].to_s.in?(%w[1 true]) && attachment.persisted?
        attachment.destroy
      end
      value_record.reload
      value_record.condition_active = active
      value_record.condition_required = required
      return if value_record.valid?

      user_survey.errors.add(:base, value_record.errors.full_messages.to_sentence) if value_record.errors.any?
    end

    def find_ranking_position(child, raw)
      return nil if raw.blank?

      child.options.detect { |option| option.id.to_s == raw.to_s } ||
        child.options.detect { |option| option.code.to_s == raw.to_s }
    end

    def clear_errors
      user_survey.errors.clear
    end
  end
end
