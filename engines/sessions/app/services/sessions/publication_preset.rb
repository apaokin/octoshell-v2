# frozen_string_literal: true

module Sessions
  class PublicationPreset
    PUBLICATION_TYPES = [
      ['article', 'Статья в журнале', 'Article in journal'],
      ['inproceedings', 'Доклад на конференции', 'Conference paper'],
      ['incollection', 'Глава в книге / сборнике', 'Book chapter'],
      ['book', 'Монография', 'Monograph'],
      ['misc', 'Препринт / тезисы', 'Preprint / thesis']
    ].freeze

    DEFAULT_RANKINGS = [
      ['scopus', 'Scopus', 'Scopus', [%w[q1 Q1 Q1], %w[q2 Q2 Q2], %w[q3 Q3 Q3], %w[q4 Q4 Q4]]],
      ['wos', 'Web of Science', 'Web of Science',
       [%w[q1 Q1 Q1], %w[q2 Q2 Q2], %w[q3 Q3 Q3], %w[q4 Q4 Q4]]],
      ['rsci', 'RSCI', 'RSCI', []],
      ['rinc', 'РИНЦ', 'РИНЦ', [['core', 'Ядро РИНЦ', 'RINC core']]],
      ['white_list', 'Белый список', 'White list',
       [['level_1', '1 уровень', 'Level 1'], ['level_2', '2 уровень', 'Level 2'],
        ['level_3', '3 уровень', 'Level 3'], ['level_4', '4 уровень', 'Level 4']]]
    ].freeze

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
        settings: { 'preset' => 'publication', 'citation_templates' => { 'default' => default_template } }
      )
      create_children(card)
      card
    end

    private

    def create_children(card)
      common = [
        ['publication_type', 'Тип публикации', 'Publication type', 'select'],
        ['author', 'Авторы', 'Authors', 'text'],
        ['title', 'Название работы', 'Title', 'text'],
        ['journal', 'Издание / сборник', 'Journal / proceedings', 'text'],
        ['year', 'Год', 'Year', 'number'],
        ['volume', 'Том', 'Volume', 'text'],
        ['number', 'Номер', 'Issue / number', 'text'],
        ['pages', 'Страницы', 'Pages', 'text'],
        ['publisher', 'Издательство', 'Publisher', 'text'],
        ['address', 'Место издания', 'Place', 'text'],
        ['doi', 'DOI', 'DOI', 'string'],
        ['url', 'URL', 'URL', 'string'],
        ['bibliography', 'Ручное библиографическое описание (необязательно)',
         'Manual bibliography (optional)', 'text']
      ]
      common.each_with_index do |(code, ru, en, kind), index|
        attrs = {
          parent: card, code: code, name_ru: ru, name_en: en, kind: kind,
          position: index, section: nil,
          required: %w[author title year].include?(code),
          semi_required: %w[journal volume number pages publisher address].include?(code),
          wide: code == 'bibliography'
        }
        if code == 'bibliography'
          attrs[:hint_ru] = 'Заполните, только если нужно вручную переопределить автоматически сформированное описание.'
          attrs[:hint_en] = 'Fill only if you want to override the automatically generated citation.'
          attrs[:settings] = { 'placeholder' => 'Авторы, название работы, издание, год, том, номер, страницы' }
        end
        if kind == 'select'
          attrs[:collection] = PUBLICATION_TYPES.map do |_code, ru_value, en_value|
            "#{ru_value}|#{en_value}"
          end.join("\r\n")
          attrs[:options_attributes] = PUBLICATION_TYPES.each_with_index.map do |(option_code, ru_value, en_value), i|
            { code: option_code, name_ru: ru_value, name_en: en_value, position: i, active: true }
          end
        end
        card.children.create!(attrs.except(:options_attributes)).tap do |child|
          attrs[:options_attributes]&.each { |option| child.options.create!(option) }
        end
      end

      card.children.create!(
        parent: card, code: 'file', name_ru: 'Файл статьи', name_en: 'Article file',
        kind: 'file', position: common.size, required: true
      )

      position = common.size + 1
      DEFAULT_RANKINGS.each do |rank_code, name_ru, name_en, positions|
        ranking = card.children.create!(
          parent: card,
          code: "ranking_#{rank_code}".parameterize(separator: '_'),
          name_ru: "Рейтинг: #{name_ru}", name_en: "Ranking: #{name_en}",
          kind: 'ranking', position: position, semi_required: false
        )
        positions.each_with_index do |(option_code, option_ru, option_en), index|
          ranking.options.create!(
            code: option_code, name_ru: option_ru, name_en: option_en,
            position: index, active: true
          )
        end
        position += 1
      end
      card.children.create!(
        parent: card, code: 'link_istina',
        name_ru: 'Ссылка: ИСТИНА (istina.msu.ru)', name_en: 'Link: ISTINA (istina.msu.ru)',
        kind: 'link', url_prefix: 'https://istina.msu.ru/', position: position
      )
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

    def default_template
      '%{author}. %{title} // %{journal}. %{year}. Т. %{volume}, № %{number}. С. %{pages}.'
    end
  end
end
