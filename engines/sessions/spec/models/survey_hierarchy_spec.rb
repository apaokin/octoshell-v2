require 'main_spec_helper'
require 'tempfile'

describe 'Survey hierarchy, cards and publications' do
  let(:session) { create(:session) }
  let(:survey) { session.surveys.create!(name_ru: 'Опрос', name_en: 'Survey') }
  let(:user) { create(:user) }
  let(:project) { create(:project) }

  it 'keeps sections nested and root fields separate from card children' do
    root = survey.sections.create!(name_ru: 'Раздел', name_en: 'Section')
    child = root.children.create!(name_ru: 'Подраздел', name_en: 'Subsection')
    field = survey.fields.create!(name_ru: 'Вопрос', name_en: 'Question', kind: 'string', section: child)
    card = survey.fields.create!(name_ru: 'Карточки', name_en: 'Cards', kind: 'cards', section: root)
    card.children.create!(name_ru: 'Поле', name_en: 'Field', kind: 'string', code: 'field')

    expect(child.parent).to eq(root)
    expect(survey.root_fields.map(&:id)).to contain_exactly(field.id, card.id)
    expect(card.children.count).to eq(1)
  end

  it 'migrates option display through field options and resolves codes/translations' do
    field = survey.fields.create!(name_ru: 'Выбор', name_en: 'Choice', kind: 'select')
    field.options.create!(code: 'yes', name_ru: 'Да', name_en: 'Yes')
    field.options.create!(code: 'no', name_ru: 'Нет', name_en: 'No')

    expect(field.localized_collection_values).to eq(['Да', 'Нет'])
    expect(field.option_label_for_answer('yes', :en)).to eq('Yes')
    expect(field.option_label_for_answer('Да', :en)).to eq('Yes')
  end

  it 'creates a publication preset with the required field order and options' do
    card = Sessions::PublicationPreset.new(survey).create!

    expect(card.kind).to eq('cards')
    expect(card.children.ordered.pluck(:code).first(16)).to eq(
      %w[doi bibtex_import publication_type istina_url article_file acknowledgement_page
         author title source year volume number pages publisher address url]
    )
    expect(card.children.ordered.pluck(:code).last(1)).to eq(%w[rankings])
    expect(card.children.find_by!(code: 'publication_type').options.pluck(:code)).to eq(
      %w[monograph journal_article collection_article]
    )
    required = %w[publication_type author istina_url article_file acknowledgement_page title source year]
    expect(card.children.select(&:required?).map(&:code)).to match_array(required)
    expect(card.children.find_by!(code: 'bibtex_import').kind).to eq('bibtex')
    expect(card.children.find_by!(code: 'doi').kind).to eq('doi')
    expect(card.children.find_by!(code: 'istina_url').regexp).to include('istina')
    expect(card.children.find_by!(code: 'article_file').settings['allowed_extensions']).to eq(['pdf'])
    expect(card.children.find_by!(code: 'rankings').kind).to eq('mselect')
    expect(card.children.find_by!(code: 'rankings').options.pluck(:code)).to include('scopus', 'rinc', 'rinc_core', 'white_list')
  end

  it 'saves a card item with required fields and citation' do
    card = Sessions::PublicationPreset.new(survey).create!
    type = card.children.find_by!(code: 'publication_type')
    author = card.children.find_by!(code: 'author')
    title = card.children.find_by!(code: 'title')
    source = card.children.find_by!(code: 'source')
    year = card.children.find_by!(code: 'year')
    istina = card.children.find_by!(code: 'istina_url')
    ack = card.children.find_by!(code: 'acknowledgement_page')
    file = card.children.find_by!(code: 'article_file')
    ranking = card.children.find_by!(code: 'rankings')

    user_survey = Sessions::UserSurvey.create!(user: user, session: session, survey: survey, project: project,
                                               state: 'filling')
    temp = Tempfile.new(['article', '.pdf'])
    temp.write('%PDF-1.4 test')
    temp.rewind
    upload = Rack::Test::UploadedFile.new(temp.path, 'application/pdf')

    fields = {
      card.id.to_s => {
        'present' => '1',
        'items' => {
          '0' => {
            'values' => {
              type.id.to_s => 'journal_article',
              author.id.to_s => 'Иванов И.И.',
              title.id.to_s => 'Тестовая статья',
              source.id.to_s => 'Журнал',
              year.id.to_s => '2024',
              istina.id.to_s => 'https://istina.msu.ru/publications/1',
              ack.id.to_s => '5',
              ranking.id.to_s => ['scopus'],
              file.id.to_s => upload
            }
          }
        }
      }
    }
    expect(Sessions::SurveyResponse.new(user_survey, fields).save).to be true

    item = user_survey.survey_items.reload.first
    expect(item.values.find_by!(survey_field_id: title.id).value).to eq('Тестовая статья')
    expect(item.values.find_by!(survey_field_id: file.id).attachment.file).to be_present
    expect(item.values.find_by!(survey_field_id: ranking.id).value).to eq(['scopus'])
    expect(item.values.find_by!(survey_field_id: type.id).value).to eq('journal_article')
    expect(item.citation).to include('Иванов И.И.', 'Тестовая статья', 'Журнал', '2024')
  ensure
    temp&.close!
  end

  it 'parses bibtex entries and maps them to source and publication type' do
    card = Sessions::PublicationPreset.new(survey).create!
    parser = Sessions::BibtexParser.new(<<~BIB)
      @article{ivanov2024,
        author = {Иванов, Иван},
        title = {Статья},
        journal = {Журнал},
        year = {2024},
        volume = {10},
        number = {2},
        pages = {1--10}
      }
      @inproceedings{petrov2025,
        author = {Петров, Пётр},
        title = {Доклад},
        booktitle = {Сборник},
        year = {2025}
      }
    BIB
    entries = parser.parse
    expect(entries.size).to eq(2)
    mapper = Sessions::BibtexMapper.new(card)
    mapped = mapper.map(entries.first)
    expect(mapped[card.children.find_by!(code: 'author').id]).to include('Иванов')
    expect(mapped[card.children.find_by!(code: 'source').id]).to eq('Журнал')
    expect(mapped[card.children.find_by!(code: 'publication_type').id]).to eq('journal_article')

    mapped_second = mapper.map(entries.second)
    expect(mapped_second[card.children.find_by!(code: 'source').id]).to eq('Сборник')
    expect(mapped_second[card.children.find_by!(code: 'publication_type').id]).to eq('collection_article')
  end

  it 'evaluates conditional fields and conditional requirements' do
    radio = survey.fields.create!(name_ru: 'Готовы?', name_en: 'Ready?', kind: 'radio', code: 'ready')
    radio.options.create!(code: 'Да', name_ru: 'Да', name_en: 'Yes')
    radio.options.create!(code: 'Нет', name_ru: 'Нет', name_en: 'No')
    topic = survey.fields.create!(name_ru: 'Тема', name_en: 'Topic', kind: 'string', code: 'talk_topic',
                                  settings: { 'condition' => { 'ready' => ['Да'] }, 'conditional_required' => true })
    user_survey = Sessions::UserSurvey.create!(user: user, session: session, survey: survey,
                                               project: project, state: 'filling')

    response = Sessions::SurveyResponse.new(user_survey, {
      radio.id.to_s => 'Нет', topic.id.to_s => 'Не должно сохраниться'
    })
    expect(response.save).to be true
    expect(user_survey.values.find_by(survey_field_id: topic.id).value).to be_blank

    response = Sessions::SurveyResponse.new(user_survey, { radio.id.to_s => 'Да', topic.id.to_s => '' })
    expect(response.save).to be false
    expect(user_survey.errors.full_messages.join).to include('Тема')

    response = Sessions::SurveyResponse.new(user_survey, { radio.id.to_s => 'Да', topic.id.to_s => 'Доклад' })
    expect(response.save).to be true
    expect(user_survey.values.find_by(survey_field_id: topic.id).value).to eq('Доклад')
  end

  it 'evaluates conditional card fields per item' do
    card = survey.fields.create!(name_ru: 'Статьи', name_en: 'Articles', kind: 'cards')
    systems = card.children.create!(name_ru: 'Индексация', name_en: 'Indexing', kind: 'mselect',
                                    code: 'index_systems', strict_collection: true, max_values: 0)
    systems.options.create!(code: 'Scopus', name_ru: 'Scopus', name_en: 'Scopus')
    systems.options.create!(code: 'WoS', name_ru: 'WoS', name_en: 'WoS')
    quartile = card.children.create!(name_ru: 'Квартиль', name_en: 'Quartile', kind: 'select',
                                     code: 'scopus_quartile', strict_collection: true,
                                     settings: { 'condition' => { 'index_systems' => ['Scopus'] },
                                                 'conditional_required' => true })
    quartile.options.create!(code: 'Q1', name_ru: 'Q1', name_en: 'Q1')
    quartile.options.create!(code: 'Q2', name_ru: 'Q2', name_en: 'Q2')
    user_survey = Sessions::UserSurvey.create!(user: user, session: session, survey: survey,
                                               project: project, state: 'filling')
    fields = lambda do |systems_value, quartile_value|
      item_attrs = {
        'values' => {
          systems.id.to_s => Array(systems_value),
          quartile.id.to_s => quartile_value
        }
      }
      item_id = user_survey.survey_items.find_by(survey_field_id: card.id)&.id
      item_attrs['id'] = item_id.to_s if item_id
      {
        card.id.to_s => {
          'present' => '1',
          'items' => { '0' => item_attrs }
        }
      }
    end

    response = Sessions::SurveyResponse.new(user_survey, fields.call(['WoS'], 'Q1'))
    expect(response.save).to be true
    item = user_survey.reload.survey_items.find_by!(survey_field_id: card.id)
    expect(item.values.find_by(survey_field_id: quartile.id)&.value).to be_blank

    response = Sessions::SurveyResponse.new(user_survey, fields.call(['Scopus'], ''))
    expect(response.save).to be false

    response = Sessions::SurveyResponse.new(user_survey, fields.call(['Scopus'], 'Q1'))
    expect(response.save).to be true
    item = user_survey.reload.survey_items.find_by!(survey_field_id: card.id)
    expect(item.values.find_by(survey_field_id: quartile.id).value).to eq('Q1')
  end

  it 'maps Zotero-style BibTeX into legacy bibliography and istina_url fields' do
    card = survey.fields.create!(name_ru: 'Публикации', name_en: 'Publications', kind: 'cards')
    bibliography = card.children.create!(name_ru: 'Библиографическое описание', name_en: 'Bibliography',
                                         kind: 'text', code: 'bibliography')
    istina = card.children.create!(name_ru: 'Ссылка на ИСТИНу', name_en: 'ISTINA URL',
                                   kind: 'link', code: 'istina_url')
    publication_file = card.children.create!(name_ru: 'Файл статьи', name_en: 'Article file',
                                             kind: 'file', code: 'article_file')
    bibtex = <<~BIB
      @article{Voevodin_2019, title={Supercomputer Lomonosov-2: Large Scale, Deep Monitoring and Fine Analytics for the User Community}, volume={6}, url={https://istina.msu.ru/publications/article/1/}, DOI={10.14529/jsfi190201}, number={2}, journal={Supercomputing Frontiers and Innovations}, author={Voevodin, Vladimir V. and Antonov, Alexander S.}, year={2019}, month={Jun.}, pages={4–11} }
    BIB
    parser = Sessions::BibtexParser.new(bibtex.dup.force_encoding(Encoding::BINARY))
    entry = parser.parse.first
    expect(entry).to be_present
    mapped = Sessions::BibtexMapper.new(card).map(entry)
    expect(mapped[bibliography.id]).to include('Supercomputer Lomonosov-2', 'Supercomputing Frontiers', '2019', '10.14529/jsfi190201')
    expect(mapped[istina.id]).to eq('https://istina.msu.ru/publications/article/1/')
    expect(mapped[publication_file.id]).to be_nil
  end

  it 'builds citations from source without missing issue, pages or publisher' do
    card = Sessions::PublicationPreset.new(survey).create!
    author = card.children.find_by!(code: 'author')
    title = card.children.find_by!(code: 'title')
    source = card.children.find_by!(code: 'source')
    year = card.children.find_by!(code: 'year')
    volume = card.children.find_by!(code: 'volume')
    number = card.children.find_by!(code: 'number')
    user_survey = Sessions::UserSurvey.create!(user: user, session: session, survey: survey,
                                               project: project, state: 'filling')
    item = user_survey.survey_items.create!(field: card, position: 0)
    item.values.create!(field: author, value: 'Иванов И.И.')
    item.values.create!(field: title, value: 'Название статьи')
    item.values.create!(field: year, value: '2024')

    citation = Sessions::PublicationCitation.new(card, item.reload).generate
    expect(citation).to include('Иванов И.И.', 'Название статьи', '2024')
    expect(citation).not_to include('Т.', '№', 'С.', '//')

    item.values.create!(field: source, value: 'Журнал')
    item.values.create!(field: volume, value: '10')
    citation = Sessions::PublicationCitation.new(card, item.reload).generate
    expect(citation).to include('Название статьи // Журнал', 'Т. 10')
    expect(citation).not_to include('№', 'С.')

    item.values.find_by!(survey_field_id: volume.id).update!(value: '')
    item.values.create!(field: number, value: '2')
    citation = Sessions::PublicationCitation.new(card, item.reload).generate
    expect(citation).to include('№ 2')
    expect(citation).not_to include('Т.', ', №')
  end

  it 'validates required fields and allows optional fields to be empty' do
    card = Sessions::PublicationPreset.new(survey).create!
    user_survey = Sessions::UserSurvey.create!(user: user, session: session, survey: survey,
                                               project: project, state: 'filling')
    temp = Tempfile.new(['article', '.pdf'])
    temp.write('%PDF-1.4 test')
    temp.rewind
    upload = Rack::Test::UploadedFile.new(temp.path, 'application/pdf')
    values = {}
    card.children.each { |child| values[child.id.to_s] = '' }
    raws = { card.id.to_s => { 'present' => '1',
                               'items' => { '0' => { 'values' => values } } } }
    expect(Sessions::SurveyResponse.new(user_survey, raws).save).to be false
    expect(user_survey.errors.full_messages.join).to include('Тип публикации', 'Ссылка на ИСТИНу',
                                                             'Файл статьи', 'Страница со ссылкой',
                                                             'Название работы', 'Издание (журнал / сборник)', 'Год')

    required_values = {
      card.children.find_by!(code: 'publication_type').id.to_s => 'monograph',
      card.children.find_by!(code: 'author').id.to_s => 'Иванов И.И.',
      card.children.find_by!(code: 'istina_url').id.to_s => 'https://istina.msu.ru/publications/1',
      card.children.find_by!(code: 'article_file').id.to_s => upload,
      card.children.find_by!(code: 'acknowledgement_page').id.to_s => '7',
      card.children.find_by!(code: 'title').id.to_s => 'Монография',
      card.children.find_by!(code: 'source').id.to_s => 'Издательство',
      card.children.find_by!(code: 'year').id.to_s => '2025'
    }
    valid_raw = { card.id.to_s => { 'present' => '1',
                                    'items' => { '0' => { 'values' => required_values } } } }
    expect(Sessions::SurveyResponse.new(user_survey, valid_raw).save).to be true
    item = user_survey.reload.survey_items.find_by!(survey_field_id: card.id)
    expect(item.values.find_by(survey_field_id: card.children.find_by!(code: 'volume').id)&.value).to be_blank
  ensure
    temp&.close!
  end

  it 'uses legacy manual bibliography override when present' do
    card = survey.fields.create!(name_ru: 'Статьи', name_en: 'Articles', kind: 'cards')
    author = card.children.create!(name_ru: 'Автор', name_en: 'Author', kind: 'string', code: 'author')
    manual = card.children.create!(name_ru: 'Описание', name_en: 'Manual', kind: 'text', code: 'bibliography')
    user_survey = Sessions::UserSurvey.create!(user: user, session: session, survey: survey,
                                               project: project, state: 'filling')
    item = user_survey.survey_items.create!(field: card, position: 0)
    item.values.create!(field: author, value: 'Иванов И.И.')
    manual_value = item.values.create!(field: manual, value: 'Иванов И.И. Статья // Журнал. 2024.')
    expect(Sessions::PublicationCitation.new(card, item.reload).generate).to eq(manual_value.value)
  end

  it 'fills structured publication fields on BibTeX import and maps source/type/istina' do
    card = Sessions::PublicationPreset.new(survey).create!
    parser = Sessions::BibtexParser.new(<<~BIB)
      @article{Voevodin_2019, title={Supercomputer Lomonosov-2}, journal={Supercomputing Frontiers}, year={2019}, pages={4--11}, author={Voevodin, Vladimir V.}, DOI={10.14529/jsfi190201}, url={https://superfri.org/x}}
    BIB
    mapped = Sessions::BibtexMapper.new(card).map(parser.parse.first)
    expect(mapped[card.children.find_by!(code: 'author').id]).to include('Voevodin')
    expect(mapped[card.children.find_by!(code: 'title').id]).to eq('Supercomputer Lomonosov-2')
    expect(mapped[card.children.find_by!(code: 'source').id]).to eq('Supercomputing Frontiers')
    expect(mapped[card.children.find_by!(code: 'publication_type').id]).to eq('journal_article')
    expect(mapped[card.children.find_by!(code: 'istina_url').id]).to be_nil
  end

  it 'evaluates HTML-style multi-key and negated conditions' do
    used = survey.fields.create!(name_ru: 'ПО', name_en: 'Software', kind: 'mselect', code: 'used',
                                 strict_collection: true, max_values: 0)
    used.options.create!(code: 'Не использовал прикладное ПО', name_ru: 'Не использовал прикладное ПО',
                         name_en: 'Not used')
    used.options.create!(code: 'MATLAB', name_ru: 'MATLAB', name_en: 'MATLAB')
    other = survey.fields.create!(name_ru: 'Доп. ПО', name_en: 'Other software', kind: 'uselect',
                                  code: 'software_other',
                                  settings: { 'condition' => { 'keys' => ['used'],
                                                               'values' => ['!Не использовал прикладное ПО'] } })
    causes = survey.fields.create!(name_ru: 'Причины', name_en: 'Causes', kind: 'mselect', code: 'causes',
                                   strict_collection: true, max_values: 0)
    causes.options.create!(code: 'Другая', name_ru: 'Другая', name_en: 'Other')
    details = survey.fields.create!(name_ru: 'Уточнение', name_en: 'Details', kind: 'text', code: 'details',
                                    settings: { 'condition' => { 'keys' => ['causes', 'barriers'],
                                                                 'values' => %w[Другая Другое] } })

    lookup = { 'used' => ['Не использовал прикладное ПО'] }
    expect(other.condition_active?(lookup)).to be false
    expect(other.condition_active?('used' => ['MATLAB'])).to be true
    expect(details.condition_active?('causes' => ['Другая'], 'barriers' => [])).to be true
    expect(details.condition_active?('causes' => [], 'barriers' => ['Другое'])).to be true
    expect(details.condition_active?('causes' => ['Память'], 'barriers' => ['Время'])).to be false
  end

  it 'reports BibTeX parse errors' do
    parser = Sessions::BibtexParser.new('@article{broken, title={x}')
    expect(parser.parse).to eq([])
    expect(parser.errors).not_to be_empty
  end

  it 'duplicates sections, fields, options and card children into another survey' do
    section = survey.sections.create!(name_ru: 'Раздел', name_en: 'Section')
    child_section = survey.sections.create!(name_ru: 'Подраздел', name_en: 'Subsection', parent: section)
    select = survey.fields.create!(name_ru: 'Выбор', name_en: 'Choice', kind: 'select', section: child_section)
    select.options.create!(code: 'yes', name_ru: 'Да', name_en: 'Yes')
    card = survey.fields.create!(name_ru: 'Статьи', name_en: 'Articles', kind: 'cards', section: section,
                                 settings: { 'preset' => 'publication' })
    card.children.create!(name_ru: 'Название', name_en: 'Title', kind: 'string', code: 'title')
    link = card.children.create!(name_ru: 'Ссылка', name_en: 'Link', kind: 'link', code: 'link',
                                 url_prefix: 'https://istina.msu.ru/')
    ranking = card.children.create!(name_ru: 'Рейтинг', name_en: 'Ranking', kind: 'ranking', code: 'ranking')
    ranking.options.create!(code: 'q1', name_ru: 'Q1', name_en: 'Q1')

    target = session.surveys.create!(name_ru: 'Копия', name_en: 'Copy')
    Sessions::SurveyDuplicator.new(survey, target).call!

    expect(target.sections.count).to eq(2)
    expect(target.root_fields.map(&:kind)).to contain_exactly('select', 'cards')
    copied_card = target.root_fields.find_by(kind: 'cards')
    expect(copied_card.settings).to eq('preset' => 'publication')
    expect(copied_card.children.map(&:code)).to contain_exactly('title', 'link', 'ranking')
    expect(copied_card.children.find_by(code: 'link').url_prefix).to eq('https://istina.msu.ru/')
    expect(copied_card.children.find_by(code: 'ranking').options.first.code).to eq('q1')
    expect(target.root_fields.find_by(kind: 'select').options.first.code).to eq('yes')
  end

  it 'groups statistics by localized option label' do
    field = survey.fields.create!(name_ru: 'Выбор', name_en: 'Choice', kind: 'select')
    field.options.create!(code: 'yes', name_ru: 'Да', name_en: 'Yes')
    user_survey = Sessions::UserSurvey.create!(user: user, session: session, survey: survey,
                                               project: project, state: 'submitted')
    Sessions::SurveyValue.create!(user_survey: user_survey, field: field, value: 'yes')
    stat = Sessions::Stat.new(session: session, survey_field: field, group_by: 'count')
    expect(stat.graph_data_for_count).to eq([['Да', 1]])
  end

  it 'renders as_json and to_html for card answers' do
    card = Sessions::PublicationPreset.new(survey).create!
    title = card.children.find_by!(code: 'title')
    user_survey = Sessions::UserSurvey.create!(user: user, session: session, survey: survey,
                                               project: project, state: 'submitted')
    item = user_survey.survey_items.create!(field: card, position: 0)
    item.values.create!(field: title, value: 'Статья для экспорта')
    item.update!(citation: 'Иванов. Статья для экспорта')

    expect(user_survey.as_json[:items].first[:values].first[:value]).to eq('Статья для экспорта')
    html = user_survey.to_html
    expect(html).to include('Статья для экспорта')
    expect(html).to include('Иванов. Статья для экспорта')
  end
end
