# frozen_string_literal: true

# == Schema Information
#
# Table name: sessions_survey_fields
#
#  id                :integer          not null, primary key
#  collection        :text
#  entity            :string(255)
#  hint_en           :string
#  hint_ru           :string(255)
#  kind              :string(255)
#  max_values        :integer          default(1)
#  name_en           :string
#  name_ru           :text
#  reference_type    :string(255)
#  regexp            :string(255)
#  required          :boolean          default(FALSE)
#  strict_collection :boolean          default(FALSE)
#  weight            :integer          default(0)
#  survey_id         :integer
#  parent_id         :integer
#  section_id        :integer
#  position          :integer          default(0), not null
#  code              :string
#  allow_custom      :boolean          default(FALSE), not null
#  ranking_system_id :integer
#  link_service_id   :integer
#  settings          :jsonb            default({}), not null
#
# Indexes
#
#  index_sessions_survey_fields_on_survey_id  (survey_id)
#

# Поле опроса
module Sessions
  class SurveyField < ApplicationRecord
    include ActionView::Helpers::JavaScriptHelper
    translates :name, :hint

    KINDS = %i[radio select mselect uselect aselect string text number url date doi bibtex
               scientometrics string_scientometrics cards file ranking link].freeze
    KINDS_COLLECTION = Hash[KINDS.map do |kind|
      [I18n.t("survey_field_kinds.#{kind}"), kind]
    end]

    ENTITIES = %i[organization positions].freeze
    ENTITIES_COLLECTION = Hash[ENTITIES.map do |entity|
      [I18n.t("survey_field_entities.#{entity}"), entity]
    end]

    ENTITIES_CLASSES = {
      organization: 'Organization',
      positions: 'Position'
    }.freeze

    belongs_to :survey, class_name: 'Sessions::Survey'
    belongs_to :parent, class_name: 'Sessions::SurveyField', optional: true, inverse_of: :children
    belongs_to :section, class_name: 'Sessions::SurveySection', optional: true

    has_many :children, class_name: 'Sessions::SurveyField', foreign_key: :parent_id, dependent: :destroy
    has_many :options, class_name: 'Sessions::SurveyFieldOption', foreign_key: :survey_field_id,
                       dependent: :destroy, inverse_of: :field
    has_many :items, class_name: 'Sessions::SurveyItem', foreign_key: :survey_field_id, dependent: :destroy

    accepts_nested_attributes_for :options, allow_destroy: true, reject_if: :reject_blank_option

    scope :roots, -> { where(parent_id: nil) }
    scope :ordered, lambda {
      order("#{table_name}.position asc, #{table_name}.weight asc, #{table_name}.#{current_locale_column(:name)} asc")
    }
    scope :sorted, -> { ordered }

    validates :kind, inclusion: { in: KINDS.map(&:to_s) }
    validates_translated :name, presence: true
    validates :code, format: { with: /\A[a-z][a-z0-9_]*\z/ }, allow_blank: true
    validates :code, uniqueness: { scope: %i[survey_id parent_id] }, allow_blank: true
    validate :parent_must_be_card
    validate :cards_depth_limit
    validate :kind_specific_associations
    validate :parent_belongs_to_same_survey
    validate :section_belongs_to_same_survey

    before_validation :normalize_code
    before_validation :inherit_survey_from_parent

    def collection_values
      if options.any?
        active_options.map(&:name)
      else
        legacy_collection_values
      end
    end

    def legacy_collection_values
      collection.to_s.each_line.find_all(&:present?).map(&:strip)
    end

    def collection_values_translated?
      legacy_collection_values.all? do |v|
        (I18n.available_locales.count - v.split('|').count).zero?
      end
    end

    def localized_collection_values
      return active_options.map(&:name) if options.any?
      return legacy_collection_values unless collection_values_translated?

      index = I18n.available_locales.find_index { |l| l == I18n.locale }
      legacy_collection_values.map { |value| value.split('|')[index] }
    end

    def localized_option_items
      if options.any?
        active_options.map do |option|
          { option: option, label: option.name, value: option.code.presence || option.name }
        end
      else
        legacy_collection_values.map { |value| { option: nil, label: value, value: value } }
      end
    end

    def option_for_answer(answer)
      key = answer.to_s
      options.detect do |option|
        option.code.to_s == key ||
          option.read_attribute(:name_ru).to_s == key ||
          option.read_attribute(:name_en).to_s == key
      end
    end

    def option_label_for_answer(answer, locale = I18n.locale)
      option = option_for_answer(answer)
      return answer.to_s unless option

      option.read_attribute(:"name_#{locale}").presence || option.name
    end

    def active_options
      options.select(&:active?).sort_by { |option| [option.position.to_i, option.id.to_i] }
    end

    def ranking_positions
      active_options
    end

    def link_url_prefix
      url_prefix.presence
    end

    def entity_source
      case entity.to_sym
      when :organization
        '/organizations.json'
      when :positions
        '/positions.json'
      end
    end

    def entity_class
      ENTITIES_CLASSES[entity.to_sym].constantize
    end

    def group
      survey.name
    end

    def code_or_default
      code.presence || (parent_id ? "field_#{id}" : nil)
    end

    def cards?
      kind == 'cards'
    end

    def file?
      kind == 'file'
    end

    def ranking?
      kind == 'ranking'
    end

    def link?
      kind == 'link'
    end

    def doi?
      kind == 'doi'
    end

    def bibtex?
      kind == 'bibtex'
    end

    def action?
      %w[bibtex].include?(kind)
    end

    def condition
      value = settings.to_h['condition']
      value.is_a?(Hash) && value.present? ? value : nil
    end

    def conditional_required?
      ActiveModel::Type::Boolean.new.cast(settings.to_h['conditional_required'])
    end

    def required_when
      value = settings.to_h['required_when']
      value.is_a?(Hash) && value.present? ? value : nil
    end

    def condition_active?(lookup)
      condition_matches?(condition, lookup)
    end

    def required_when_active?(lookup)
      return false if required_when.blank?

      condition_matches?(required_when, lookup)
    end

    def effective_required?(active, lookup)
      required? || (conditional_required? && active) || required_when_active?(lookup)
    end

    def condition_answer_values(raw)
      values = Array(raw).compact.map(&:to_s).reject(&:blank?)
      expanded = values + values.map { |value| option_label_for_answer(value) }
      expanded.compact.map(&:to_s).uniq
    end

    def field_setting(key, default = nil)
      settings.to_h[key].presence || default
    end

    def card_title_label
      localized_card_meta('card_title')
    end

    def card_one_label
      localized_card_meta('card_one')
    end

    def add_item_label
      one = card_one_label
      return I18n.t('sessions.user_survey_fields.cards_field.add_default') if one.blank?

      I18n.t('sessions.user_survey_fields.cards_field.add_named', item: one)
    end

    def remove_item_label
      one = card_one_label
      return I18n.t('sessions.user_survey_fields.cards_field.remove_default') if one.blank?

      I18n.t('sessions.user_survey_fields.cards_field.remove_named', item: one)
    end

    def bibtex_import?
      return true if settings.to_h['bibtex_import'].to_s == 'true' || settings.to_h['preset'] == 'publication'

      children.any?(&:bibtex?)
    end

    def condition_json
      (settings.to_h['condition'] || {}).to_json
    end

    def condition_json=(value)
      parsed = value.to_s.strip.empty? ? nil : JSON.parse(value)
      assign_setting('condition', parsed.presence)
    rescue JSON::ParserError
      errors.add(:settings, I18n.t('sessions.survey_field.invalid_json'))
    end

    def required_when_json
      (settings.to_h['required_when'] || {}).to_json
    end

    def required_when_json=(value)
      parsed = value.to_s.strip.empty? ? nil : JSON.parse(value)
      assign_setting('required_when', parsed.presence)
    rescue JSON::ParserError
      errors.add(:settings, I18n.t('sessions.survey_field.invalid_json'))
    end

    def conditional_required_flag
      conditional_required?
    end

    def conditional_required_flag=(value)
      assign_setting('conditional_required', ActiveModel::Type::Boolean.new.cast(value))
    end

    private

    def assign_setting(key, value)
      hash = settings.to_h.dup
      if value.present?
        hash[key] = value
      else
        hash.delete(key)
      end
      self.settings = hash
    end

    def condition_matches?(condition_hash, lookup)
      return true if condition_hash.blank?

      hash = condition_hash.to_h
      if hash.key?('keys') || hash.key?(:keys)
        keys = Array(hash['keys'] || hash[:keys]).map(&:to_s)
        expected_values = Array(hash['values'] || hash[:values]).map(&:to_s)
        values = keys.flat_map { |key| resolve_condition_value(key, lookup) }.compact.map(&:to_s)
        return !values.include?(expected_values.first.delete_prefix('!')) if expected_values.first&.start_with?('!')

        return expected_values.any? { |value| values.include?(value) }
      end

      pairs = hash.reject { |key, _| key.to_s == 'note' }
      return true if pairs.empty?

      pairs.all? do |key, expected|
        values = resolve_condition_value(key.to_s, lookup).compact.map(&:to_s)
        expected_values = Array(expected).map(&:to_s)
        if expected_values.first&.start_with?('!')
          !values.include?(expected_values.first.delete_prefix('!'))
        else
          expected_values.any? { |value| values.include?(value) }
        end
      end
    end

    def resolve_condition_value(key, lookup)
      resolved = if lookup.respond_to?(:call)
                   lookup.call(key.to_s)
                 else
                   lookup[key.to_s] || lookup[key.to_sym]
                 end
      Array(resolved)
    end

    def localized_card_meta(key)
      locale_key = "#{key}_#{I18n.locale}"
      settings.to_h[locale_key].presence || settings.to_h[key].presence
    end

    def reject_blank_option(attributes)
      names = [
        attributes['name_ru'], attributes['name_en'],
        attributes[:name_ru], attributes[:name_en]
      ]
      names.all?(&:blank?)
    end

    def normalize_code
      self.code = code.to_s.strip.downcase.presence if code.present?
    end

    def inherit_survey_from_parent
      self.survey_id ||= parent.survey_id if parent.present?
    end

    def parent_must_be_card
      return if parent.blank?

      errors.add(:parent, I18n.t('sessions.survey_field.parent_must_be_card')) unless parent.cards?
    end

    def cards_depth_limit
      return unless kind == 'cards' && parent_id.present?

      errors.add(:parent, I18n.t('sessions.survey_field.cards_depth_limit'))
    end

    def kind_specific_associations
      errors.add(:code, I18n.t('sessions.survey_field.code_required_for_child')) if parent_id.present? && code.blank?
      return unless %w[file ranking link doi bibtex].include?(kind) && parent_id.blank?

      errors.add(:parent, I18n.t('sessions.survey_field.must_be_card_child'))
    end

    def parent_belongs_to_same_survey
      return if parent.blank?

      errors.add(:parent, I18n.t('sessions.survey_field.parent_must_belong_to_survey')) if parent.survey_id != survey_id
    end

    def section_belongs_to_same_survey
      return if section.blank?

      return unless section.survey_id != survey_id

      errors.add(:section,
                 I18n.t('sessions.survey_field.section_must_belong_to_survey'))
    end
  end
end
