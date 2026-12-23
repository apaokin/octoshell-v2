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

  it 'creates a publication preset with editable child fields and catalogs' do
    card = Sessions::PublicationPreset.new(survey).create!

    expect(card.kind).to eq('cards')
    expect(card.children.pluck(:code)).to include('author', 'title', 'journal', 'file')
    expect(card.children.detect { |c| c.code == 'file' }.required?).to be true
    ranking = card.children.detect { |c| c.kind == 'ranking' }
    link = card.children.detect { |c| c.kind == 'link' }
    expect(ranking).to be_present
    expect(ranking.options.map(&:code)).to include('q1', 'q2', 'q3', 'q4')
    expect(link).to be_present
    expect(link.url_prefix).to eq('https://istina.msu.ru/')
    expect(card.children.detect { |c| c.code == 'publication_type' }.options.map(&:code)).to include('article')
  end

  it 'saves a card item with a file, ranking, link and citation' do
    card = Sessions::PublicationPreset.new(survey).create!
    author = card.children.find_by!(code: 'author')
    title = card.children.find_by!(code: 'title')
    year = card.children.find_by!(code: 'year')
    file = card.children.find_by!(code: 'file')
    ranking = card.children.find_by(kind: 'ranking')
    link = card.children.find_by(kind: 'link')
    position = ranking.options.first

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
              author.id.to_s => 'Иванов И.И.',
              title.id.to_s => 'Тестовая статья',
              year.id.to_s => '2024',
              ranking.id.to_s => position.id.to_s,
              link.id.to_s => 'https://istina.msu.ru/publications/1',
              file.id.to_s => upload
            }
          }
        }
      }
    }
    service = Sessions::SurveyResponse.new(user_survey, fields)
    expect(service.missing_semi_required).to be_present
    expect(Sessions::SurveyResponse.new(user_survey, fields, confirm_missing: true).save).to be true

    item = user_survey.survey_items.reload.first
    expect(item.values.find_by!(survey_field_id: title.id).value).to eq('Тестовая статья')
    file_value = item.values.find_by!(survey_field_id: file.id)
    expect(file_value.attachment.file).to be_present
    expect(item.values.find_by!(survey_field_id: ranking.id).reference).to eq(position)
    expect(item.citation).to include('Иванов И.И.', 'Тестовая статья', '2024')
  ensure
    temp&.close!
  end

  it 'parses bibtex entries and maps them to card fields' do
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
    expect(mapped[card.children.find_by!(code: 'author').id]).to eq('Иванов, Иван')
    expect(mapped[card.children.find_by!(code: 'journal').id]).to eq('Журнал')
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

  it 'maps Zotero-style BibTeX into bibliography and istina_url fields' do
    card = survey.fields.create!(name_ru: 'Публикации', name_en: 'Publications', kind: 'cards')
    bibliography = card.children.create!(name_ru: 'Библиографическое описание', name_en: 'Bibliography',
                                         kind: 'text', code: 'bibliography')
    istina = card.children.create!(name_ru: 'Ссылка на ИСТИНу', name_en: 'ISTINA URL',
                                   kind: 'url', code: 'istina_url')
    publication_file = card.children.create!(name_ru: 'Файл статьи', name_en: 'Article file',
                                             kind: 'file', code: 'article_file')
    bibtex = <<~BIB
      @article{Voevodin_2019, title={Supercomputer Lomonosov-2: Large Scale, Deep Monitoring and Fine Analytics for the User Community}, volume={6}, url={https://superfri.org/index.php/superfri/article/view/278}, DOI={10.14529/jsfi190201}, number={2}, journal={Supercomputing Frontiers and Innovations}, author={Voevodin, Vladimir V. and Antonov, Alexander S.}, year={2019}, month={Jun.}, pages={4–11} }
    BIB
    parser = Sessions::BibtexParser.new(bibtex.dup.force_encoding(Encoding::BINARY))
    entry = parser.parse.first
    expect(entry).to be_present
    mapped = Sessions::BibtexMapper.new(card).map(entry)
    expect(mapped[bibliography.id]).to include('Supercomputer Lomonosov-2', 'Supercomputing Frontiers', '2019', '10.14529/jsfi190201')
    expect(mapped[istina.id]).to eq('https://superfri.org/index.php/superfri/article/view/278')
    expect(mapped[publication_file.id]).to be_nil
  end

  it 'uses manual bibliography override when provided' do
    card = Sessions::PublicationPreset.new(survey).create!
    author = card.children.find_by!(code: 'author')
    title = card.children.find_by!(code: 'title')
    year = card.children.find_by!(code: 'year')
    manual = card.children.find_by!(code: 'bibliography')
    user_survey = Sessions::UserSurvey.create!(user: user, session: session, survey: survey,
                                               project: project, state: 'filling')
    item = user_survey.survey_items.create!(field: card, position: 0)
    item.values.create!(field: author, value: 'Иванов И.И.')
    item.values.create!(field: title, value: 'Статья')
    item.values.create!(field: year, value: '2024')
    manual_value = item.values.create!(field: manual, value: 'Иванов И.И. Статья // Журнал. 2024.')
    expect(Sessions::PublicationCitation.new(card, item.reload).generate).to eq(manual_value.value)

    manual_value.update!(value: '')
    generated = Sessions::PublicationCitation.new(card, item.reload).generate
    expect(generated).to include('Иванов И.И.', 'Статья', '2024')
  end

  it 'fills structured publication fields and leaves manual bibliography empty on BibTeX import' do
    card = Sessions::PublicationPreset.new(survey).create!
    parser = Sessions::BibtexParser.new(<<~BIB)
      @article{Voevodin_2019, title={Supercomputer Lomonosov-2}, journal={Supercomputing Frontiers}, year={2019}, pages={4--11}, author={Voevodin, Vladimir V.}, DOI={10.14529/jsfi190201}}
    BIB
    mapped = Sessions::BibtexMapper.new(card).map(parser.parse.first)
    expect(mapped[card.children.find_by!(code: 'author').id]).to include('Voevodin')
    expect(mapped[card.children.find_by!(code: 'title').id]).to eq('Supercomputer Lomonosov-2')
    expect(mapped[card.children.find_by!(code: 'journal').id]).to eq('Supercomputing Frontiers')
    expect(mapped[card.children.find_by!(code: 'bibliography').id]).to be_nil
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
