# frozen_string_literal: true

module Sessions
  class PublicationPreset
    PUBLICATION_TYPES = [
      ['monograph', 'Монография', 'Monograph'],
      ['journal_article', 'Статья в журнале', 'Journal article'],
      ['collection_article', 'Статья в сборнике', 'Collection article']
    ].freeze

    RANKING_OPTIONS = [
      ['scopus', 'Scopus', 'Scopus'],
      ['wos', 'Web of Science', 'Web of Science'],
      ['rsci', 'RSCI', 'RSCI'],
      ['rinc', 'РИНЦ', 'РИНЦ'],
      ['rinc_core', 'Ядро РИНЦ', 'RINC core'],
      ['white_list', 'Белый список', 'White list']
    ].freeze
    ISTINA_URL = %r{\Ahttps?://istina\.(?:msu\.ru|fnkcrr\.ru)/\S*\z}i

    def initialize(survey, section: nil, name_ru: 'Публикации', name_en: 'Publications')
      @survey = survey
      @section = section
      @name_ru = name_ru
      @name_en = name_en
    end

    def create!
      card = @survey.fields.create!(
        kind: 'cards',
        name_ru: @name_ru,
        name_en: @name_en,
        code: next_code('publications'),
        section: @section,
        position: next_position,
        max_values: 0,
        settings: {
          'preset' => 'publication',
          'card_title_ru' => 'Публикация', 'card_title_en' => 'Publication',
          'card_one_ru' => 'публикацию', 'card_one_en' => 'publication'
        }
      )
      create_children(card)
      card
    end

    private

    def create_children(card)
      common = [
        ['doi', 'DOI', 'DOI', 'doi'],
        ['bibtex_import', 'Загрузка из BibTeX', 'Load from BibTeX', 'bibtex'],
        ['publication_type', 'Тип публикации', 'Publication type', 'select'],
        ['istina_url', 'Ссылка на ИСТИНу', 'ISTINA link', 'link'],
        ['article_file', 'Файл статьи (PDF)', 'Article file (PDF)', 'file'],
        ['acknowledgement_page', 'Страница со ссылкой на использование ресурсов СКЦ МГУ',
         'Page with SKC acknowledgement', 'number'],
        ['author', 'Авторы', 'Authors', 'text'],
        ['title', 'Название работы', 'Title', 'text'],
        ['source', 'Издание (журнал / сборник)', 'Source (journal / proceedings)', 'text'],
        ['year', 'Год', 'Year', 'number'],
        ['volume', 'Том', 'Volume', 'string'],
        ['number', 'Номер / выпуск', 'Issue / number', 'string'],
        ['pages', 'Страницы / номер статьи', 'Pages / article number', 'string'],
        ['publisher', 'Издательство', 'Publisher', 'string'],
        ['address', 'Место издания', 'Place', 'string'],
        ['url', 'URL', 'URL', 'url']
      ]
      required_codes = %w[publication_type author istina_url article_file acknowledgement_page title source year]
      wide_codes = %w[doi bibtex_import author istina_url article_file title source]

      common.each_with_index do |(code, ru, en, kind), index|
        field_settings = {}
        field_settings['placeholder'] = '10.xxxx/xxxxx' if code == 'doi'
        field_settings['allowed_extensions'] = ['pdf'] if code == 'article_file'
        field_settings['regexp'] = '\\A[1-9]\\d*\\z' if code == 'acknowledgement_page'
        field_settings['regexp'] = '\\A(19|20)\\d{2}\\z' if code == 'year'
        field_settings['year'] = true if code == 'year'
        field_settings['placeholder'] = '2025' if code == 'year'

        attrs = {
          parent: card, code: code, name_ru: ru, name_en: en, kind: kind,
          position: index, section: nil,
          required: required_codes.include?(code),
          wide: wide_codes.include?(code),
          settings: field_settings,
          regexp: field_settings['regexp'],
          url_prefix: nil
        }
        if code == 'istina_url'
          attrs[:regexp] = ISTINA_URL.source
          attrs[:hint_ru] = 'Укажите ссылку на страницу публикации в ИС «Истина» (istina.msu.ru).'
          attrs[:hint_en] = 'Specify the publication page link in ISTINA (istina.msu.ru).'
        end
        if kind == 'select'
          attrs[:strict_collection] = true
          attrs[:collection] = PUBLICATION_TYPES.map { |_code, ru_value, en_value| "#{ru_value}|#{en_value}" }.join("\r\n")
          attrs[:options_attributes] = PUBLICATION_TYPES.each_with_index.map do |(option_code, ru_value, en_value), i|
            { code: option_code, name_ru: ru_value, name_en: en_value, position: i, active: true }
          end
        end
        card.children.create!(attrs.except(:options_attributes)).tap do |child|
          attrs[:options_attributes]&.each { |option| child.options.create!(option) }
        end
      end

      rankings = card.children.create!(
        parent: card, code: 'rankings',
        name_ru: 'Рейтинги', name_en: 'Rankings',
        kind: 'mselect', position: common.size,
        strict_collection: true, max_values: 0,
        settings: {}
      )
      RANKING_OPTIONS.each_with_index do |(option_code, option_ru, option_en), index|
        rankings.options.create!(
          code: option_code, name_ru: option_ru, name_en: option_en,
          position: index, active: true
        )
      end
    end

    def next_code(base)
      code = base
      i = 2
      while @survey.fields.exists?(code: code)
        code = "#{base}_#{i}"
        i += 1
      end
      code
    end

    def next_position
      @survey.fields.roots.maximum(:position).to_i + 1
    end
  end
end
