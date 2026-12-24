require 'main_spec_helper'
require 'tempfile'

feature 'Survey cards and BibTeX in browser', js: true do
  background do
    @project = create(:project, title: 'JS Project', state: 'active')
    @project.member_owner.update_column(:project_access_state, 'allowed')
    @user = create(:user, email: 'js_user@example.com', password: '123456')
    @project.members.create!(user: @user, project_access_state: 'allowed')
    @session = Sessions::Session.create!(
      description_ru: 'JS session', description_en: 'JS session',
      motivation_ru: 'JS motivation', motivation_en: 'JS motivation',
      receiving_to: Date.tomorrow, state: 'active', started_at: Time.zone.now
    )
    @session.involved_projects << @project
    @survey = @session.surveys.create!(name_ru: 'JS Survey', name_en: 'JS Survey')
    @section = @survey.sections.create!(name_ru: 'Раздел JS', name_en: 'JS Section')
    @user_survey = Sessions::UserSurvey.create!(
      user: @user, session: @session, survey: @survey, project: @project, state: 'filling'
    )
    sign_in(@user)
  end

  after do
    @tempfile&.close!
  end

  scenario 'adds and removes cards and uploads a required file' do
    card = @survey.fields.create!(name_ru: 'Статьи', name_en: 'Articles', kind: 'cards',
                                  section: @section, max_values: 2)
    title = card.children.create!(name_ru: 'Название', name_en: 'Title', kind: 'string',
                                  code: 'title', required: true)
    file = card.children.create!(name_ru: 'Файл', name_en: 'File', kind: 'file',
                                 code: 'file', required: true)
    @tempfile = Tempfile.new(['js_article', '.pdf'])
    @tempfile.write('%PDF-1.4 browser test')
    @tempfile.rewind

    visit sessions.user_survey_path(@user_survey)
    click_button 'Добавить'
    click_button 'Добавить'
    expect(page).to have_css('.cards-items .card-item', count: 2)

    find('.cards-items .card-item:first-child .remove-card').click
    expect(page).to have_css('.cards-items .card-item', count: 1)

    within('.cards-items .card-item') do
      find("input[name*='[values][#{title.id}]']").set('Статья из браузера')
      find("input[type=file][name*='[values][#{file.id}]']").set(@tempfile.path)
    end
    click_button 'Отправить'

    expect(@user_survey.reload.state).to eq('submitted')
    item = @user_survey.survey_items.find_by!(survey_field_id: card.id)
    expect(item.values.find_by!(survey_field_id: title.id).value).to eq('Статья из браузера')
    expect(item.values.find_by!(survey_field_id: file.id).attachment.file).to be_present
  end

  scenario 'adds custom values in select and user list' do
    select_field = @survey.fields.create!(name_ru: 'Выбор', name_en: 'Choice', kind: 'select',
                                          section: @section, allow_custom: true)
    select_field.options.create!(code: 'yes', name_ru: 'Да', name_en: 'Yes', position: 0)
    list_field = @survey.fields.create!(name_ru: 'Свободный список', name_en: 'Free list',
                                        kind: 'uselect', section: @section)

    visit sessions.user_survey_path(@user_survey)
    page.execute_script("$('select[name=\"fields[#{select_field.id}]\"]').val('__custom__').trigger('change')")
    find("input.allow-custom-input[name='fields[#{select_field.id}]']").set('Свой вариант')
    list_wrapper = find(:xpath, "//div[contains(@class,'survey-field')][.//h4[contains(.,'Свободный список')]]")
    within(list_wrapper) do
      find('.add-custom-value').click
      all("input[name='fields[#{list_field.id}][]']").last.set('Элемент списка')
    end
    click_button 'Отправить'

    expect(@user_survey.reload.state).to eq('submitted')
    expect(@user_survey.values.find_by!(survey_field_id: select_field.id).value).to eq('Свой вариант')
    expect(@user_survey.values.find_by!(survey_field_id: list_field.id).value).to eq(['Элемент списка'])
  end

  scenario 'imports BibTeX into block and into a specific card' do
    card = Sessions::PublicationPreset.new(@survey, section: @section).create!
    author = card.children.find_by!(code: 'author')
    title = card.children.find_by!(code: 'title')
    bibtex = <<~BIB
      @article{one, author={Иванов И.}, title={Первая статья}, journal={Журнал}, year={2024}}
      @inproceedings{two, author={Петров П.}, title={Второй доклад}, booktitle={Сборник}, year={2025}}
    BIB

    @tempfile = Tempfile.new(['articles', '.bib'])
    @tempfile.write(bibtex)
    @tempfile.rewind
    visit sessions.user_survey_path(@user_survey)
    find('.bibtex-block-import .bibtex-file').set(@tempfile.path)
    find('.bibtex-block-import .bibtex-import-btn').click
    expect(page).to have_css(".survey-cards[data-field-id='#{card.id}'] .cards-items .card-item", count: 2)
    expect(all(".survey-cards[data-field-id='#{card.id}'] .cards-items .card-item")[0]
             .find("[name*='[values][#{author.id}]']").value).to include('Иванов')

    # Отдельный импорт в конкретную карточку с выбором записи.
    card2 = @survey.fields.create!(name_ru: 'Отдельная статья', name_en: 'Single article',
                                   kind: 'cards', section: @section,
                                   settings: { 'bibtex_import' => true })
    card2.children.create!(name_ru: 'Загрузка из BibTeX', name_en: 'Load from BibTeX',
                           kind: 'bibtex', code: 'bibtex_import', position: 0)
    title2 = card2.children.create!(name_ru: 'Название', name_en: 'Title', kind: 'string', code: 'title', position: 1)
    visit sessions.user_survey_path(@user_survey)
    find(".survey-cards[data-field-id='#{card2.id}'] .add-card").click
    within(".survey-cards[data-field-id='#{card2.id}'] .cards-items .card-item") do
      find('.bibtex-inline .bibtex-file').set(@tempfile.path)
      accept_alert do
        find('.bibtex-inline .bibtex-import-btn').click
      end
      find('.bibtex-entry-select').select('two')
      expect(find("[name*='[values][#{title2.id}]']").value).to eq('Второй доклад')
      expect(find('.card-raw-bibtex', visible: :all).value).to include('@inproceedings')
    end
  end

  scenario 'keeps all legacy field types working in the UI' do
    radio = @survey.fields.create!(name_ru: 'Радио', name_en: 'Radio', kind: 'radio',
                                   section: @section, strict_collection: true)
    radio.options.create!(code: 'yes', name_ru: 'Да', name_en: 'Yes', position: 0)
    radio.options.create!(code: 'no', name_ru: 'Нет', name_en: 'No', position: 1)
    select = @survey.fields.create!(name_ru: 'Список', name_en: 'Select', kind: 'select',
                                    section: @section, strict_collection: true)
    select.options.create!(code: 'opt1', name_ru: 'Опция 1', name_en: 'Option 1', position: 0)
    select.options.create!(code: 'opt2', name_ru: 'Опция 2', name_en: 'Option 2', position: 1)
    multi = @survey.fields.create!(name_ru: 'Множественный', name_en: 'Multi', kind: 'mselect',
                                   section: @section, strict_collection: true)
    multi.options.create!(code: 'm1', name_ru: 'М1', name_en: 'M1', position: 0)
    multi.options.create!(code: 'm2', name_ru: 'М2', name_en: 'M2', position: 1)
    userlist = @survey.fields.create!(name_ru: 'Польз. список', name_en: 'User list',
                                      kind: 'uselect', section: @section)
    string_field = @survey.fields.create!(name_ru: 'Строка', name_en: 'String', kind: 'string', section: @section)
    text_field = @survey.fields.create!(name_ru: 'Текст', name_en: 'Text', kind: 'text', section: @section)
    number_field = @survey.fields.create!(name_ru: 'Число', name_en: 'Number', kind: 'number', section: @section)
    sciento = @survey.fields.create!(name_ru: 'Наукометрия', name_en: 'Sciento', kind: 'scientometrics',
                                     section: @section)
    sciento.options.create!(name_ru: 'Статьи', name_en: 'Articles', position: 0)
    sciento.options.create!(name_ru: 'Книги', name_en: 'Books', position: 1)
    string_sciento = @survey.fields.create!(name_ru: 'Наукометрия строк', name_en: 'String sciento',
                                            kind: 'string_scientometrics', section: @section)
    string_sciento.options.create!(name_ru: 'Статьи', name_en: 'Articles', position: 0)
    string_sciento.options.create!(name_ru: 'Книги', name_en: 'Books', position: 1)

    visit sessions.user_survey_path(@user_survey)
    expect(page.body).to include('Радио', 'Список', 'Множественный', 'Наукометрия')
    find("input[name='fields[#{radio.id}]'][value='yes']").click
    page.execute_script("$('select[name=\"fields[#{select.id}]\"]').val('opt2').trigger('change')")
    find("input[type=checkbox][name='fields[#{multi.id}][]'][value='m1']").check
    find("input[name='fields[#{userlist.id}][]']").set('Своё значение')
    find("input[name='fields[#{string_field.id}]']").set('Строка')
    find("textarea[name='fields[#{text_field.id}]']").set('Текст ответа')
    find("input[name='fields[#{number_field.id}]']").set('42')
    all("input[name='fields[#{sciento.id}][]']")[0].set('3')
    all("input[name='fields[#{sciento.id}][]']")[1].set('5')
    all("input[name='fields[#{string_sciento.id}][]']")[0].set('A')
    all("input[name='fields[#{string_sciento.id}][]']")[1].set('B')
    click_button 'Отправить'

    expect(@user_survey.reload.state).to eq('submitted')
    expect(@user_survey.values.find_by!(survey_field_id: radio.id).value).to eq('yes')
    expect(@user_survey.values.find_by!(survey_field_id: select.id).value).to eq('opt2')
    expect(@user_survey.values.find_by!(survey_field_id: multi.id).value).to contain_exactly('m1')
    expect(@user_survey.values.find_by!(survey_field_id: userlist.id).value).to eq(['Своё значение'])
    expect(@user_survey.values.find_by!(survey_field_id: string_field.id).value).to eq('Строка')
    expect(@user_survey.values.find_by!(survey_field_id: text_field.id).value).to eq('Текст ответа')
    expect(@user_survey.values.find_by!(survey_field_id: number_field.id).value.to_s).to eq('42')
    expect(@user_survey.values.find_by!(survey_field_id: sciento.id).value).to eq(['3', '5'])
    expect(@user_survey.values.find_by!(survey_field_id: string_sciento.id).value).to eq(['A', 'B'])
    expect(page.body).to include('Да', 'Опция 2', 'Строка', '42')
  end

  scenario 'imports BibTeX into bibliography card and allows attaching article PDF' do
    card = @survey.fields.create!(name_ru: 'Публикации', name_en: 'Publications', kind: 'cards',
                                  section: @section, max_values: 0,
                                  settings: { 'bibtex_import' => true })
    bibliography = card.children.create!(name_ru: 'Библиографическое описание', name_en: 'Bibliography',
                                         kind: 'text', code: 'bibliography', wide: true,
                                         hint_ru: 'Формат: Авторы, название работы, издание, год, том, номер, страницы.',
                                         settings: { 'placeholder' => 'Авторы, название работы, издание, год, том, номер, страницы' })
    card.children.create!(name_ru: 'Ссылка на ИСТИНу', name_en: 'ISTINA', kind: 'url',
                          code: 'istina_url', wide: true)
    article_file = card.children.create!(name_ru: 'Файл статьи (PDF)', name_en: 'Article file',
                                         kind: 'file', code: 'article_file', required: true, wide: true)
    bibtex = <<~BIB
      @article{Voevodin_2019, title={Supercomputer Lomonosov-2: Large Scale, Deep Monitoring and Fine Analytics for the User Community}, volume={6}, url={https://superfri.org/index.php/superfri/article/view/278}, DOI={10.14529/jsfi190201}, number={2}, journal={Supercomputing Frontiers and Innovations}, author={Voevodin, Vladimir V. and Antonov, Alexander S.}, year={2019}, month={Jun.}, pages={4–11} }
    BIB
    @tempfile = Tempfile.new(['lomonosov', '.bib'])
    @tempfile.write(bibtex)
    @tempfile.rewind

    visit sessions.user_survey_path(@user_survey)
    find('.bibtex-block-import .bibtex-file').set(@tempfile.path)
    find('.bibtex-block-import .bibtex-import-btn').click
    expect(page).to have_css(".survey-cards[data-field-id='#{card.id}'] .cards-items .card-item", count: 1)
    within(".survey-cards[data-field-id='#{card.id}'] .cards-items .card-item") do
      expect(find("[name*='[values][#{bibliography.id}]']").value).to include('Supercomputer Lomonosov-2')
      expect(find("[name*='[values][#{article_file.id}]']", visible: :all)).to be_present
    end
    find(".survey-cards[data-field-id='#{card.id}'] .add-card").click
    within(".survey-cards[data-field-id='#{card.id}'] .cards-items .card-item:last-child") do
      expect(find("textarea[name*='[values][#{bibliography.id}]']")['placeholder'])
        .to include('Авторы, название работы')
      expect(page).to have_content('Формат: Авторы, название работы')
    end
  end

  scenario 'loads publication fields by DOI button into empty fields' do
    card = @survey.fields.create!(name_ru: 'Статьи', name_en: 'Articles', kind: 'cards', section: @section)
    doi_field = card.children.create!(name_ru: 'DOI', name_en: 'DOI', kind: 'doi', code: 'doi', position: 0)
    title_field = card.children.create!(name_ru: 'Название', name_en: 'Title', kind: 'string', code: 'title', position: 1)
    source_field = card.children.create!(name_ru: 'Издание', name_en: 'Source', kind: 'string', code: 'source', position: 2)

    visit sessions.user_survey_path(@user_survey)
    within(".survey-cards[data-field-id='#{card.id}']") do
      click_button 'Добавить'
    end
    within(".survey-cards[data-field-id='#{card.id}'] .cards-items .card-item") do
      find("input[name*='[values][#{doi_field.id}]']").set('10.1234/test')
      page.execute_script("""
        $.ajax = function(opts) {
          var d = $.Deferred();
          d.resolve({provider: 'crossref', provider_name: 'Crossref',
                     values: #{ { doi_field.id.to_s => '10.1234/test',
                                  title_field.id.to_s => 'Статья из DOI',
                                  source_field.id.to_s => 'Журнал из DOI' }.to_json }});
          return d.promise();
        };
      """)
      find('.doi-lookup-btn').click
      expect(find("input[name*='[values][#{title_field.id}]']").value).to eq('Статья из DOI')
      expect(find("input[name*='[values][#{source_field.id}]']").value).to eq('Журнал из DOI')
      expect(find('.doi-status').text).to include('Crossref')
    end
  end

  scenario 'shows rate limit message when DOI services are exhausted' do
    card = @survey.fields.create!(name_ru: 'Статьи', name_en: 'Articles', kind: 'cards', section: @section)
    doi_field = card.children.create!(name_ru: 'DOI', name_en: 'DOI', kind: 'doi', code: 'doi', position: 0)
    visit sessions.user_survey_path(@user_survey)
    within(".survey-cards[data-field-id='#{card.id}']") do
      click_button 'Добавить'
    end
    within(".survey-cards[data-field-id='#{card.id}'] .cards-items .card-item") do
      find("input[name*='[values][#{doi_field.id}]']").set('10.1234/limited')
      page.execute_script("""
        $.ajax = function(opts) {
          var d = $.Deferred();
          d.reject({responseJSON: {error: 'rate_limited', provider: 'crossref,openalex,doi',
                                   provider_name: 'Crossref, OpenAlex, DOI.org'}});
          return d.promise();
        };
      """)
      find('.doi-lookup-btn').click
      expect(find('.doi-status').text).to include('Crossref, OpenAlex, DOI.org')
      expect(find('.doi-status').text).to include('лимит')
    end
  end

  scenario 'keeps section navigation visible while scrolling' do
    20.times do |i|
      @survey.fields.create!(name_ru: "Вопрос #{i}", name_en: "Question #{i}",
                             kind: 'string', section: @section, position: i)
    end
    visit sessions.user_survey_path(@user_survey)
    page.execute_script("window.scrollTo(0, 700)")
    page.execute_script("$(window).trigger('scroll')")
    expect(page.evaluate_script("$('.survey-sidebar').css('position')")).to eq('fixed')
    expect(page.evaluate_script("$('.survey-sidebar')[0].getBoundingClientRect().top")).to be_between(0, 100)
    expect(find('.survey-sidebar')).to be_visible
  end

  scenario 'shows conditional fields and toggles all conditional fields' do
    radio = @survey.fields.create!(name_ru: 'Готовы выступить?', name_en: 'Ready?', kind: 'radio',
                                   code: 'ready', section: @section, strict_collection: true)
    radio.options.create!(code: 'Да', name_ru: 'Да', name_en: 'Yes', position: 0)
    radio.options.create!(code: 'Нет', name_ru: 'Нет', name_en: 'No', position: 1)
    cond = @survey.fields.create!(name_ru: 'Тема доклада', name_en: 'Talk topic', kind: 'string',
                                  code: 'talk_topic', section: @section,
                                  settings: { 'condition' => { 'ready' => ['Да'] },
                                              'conditional_required' => true })

    visit sessions.user_survey_path(@user_survey)
    expect(page).to have_css(".survey-field[data-field-code='talk_topic']", visible: false)
    expect(page).to have_no_css('input[name="show_all_conditional"]')

    find("input[name='fields[#{radio.id}]'][value='Да']").click
    expect(page).to have_css(".survey-field[data-field-code='talk_topic']", visible: true)
    expect(find("input[name='fields[#{cond.id}]']")).not_to be_disabled
    find("input[name='fields[#{cond.id}]']").set('Мой доклад')
    click_button 'Отправить'

    expect(@user_survey.reload.state).to eq('submitted')
    expect(@user_survey.values.find_by!(survey_field_id: cond.id).value).to eq('Мой доклад')
  end

  scenario 'shows conditional fields inside a card' do
    card = @survey.fields.create!(name_ru: 'Статьи', name_en: 'Articles', kind: 'cards', section: @section)
    systems = card.children.create!(name_ru: 'Индексация', name_en: 'Indexing', kind: 'mselect',
                                    code: 'index_systems', strict_collection: true, max_values: 0)
    systems.options.create!(code: 'Scopus', name_ru: 'Scopus', name_en: 'Scopus', position: 0)
    systems.options.create!(code: 'WoS', name_ru: 'WoS', name_en: 'WoS', position: 1)
    quartile = card.children.create!(name_ru: 'Квартиль', name_en: 'Quartile', kind: 'select',
                                     code: 'scopus_quartile', strict_collection: true,
                                     settings: { 'condition' => { 'index_systems' => ['Scopus'] },
                                                 'conditional_required' => true })
    quartile.options.create!(code: 'Q1', name_ru: 'Q1', name_en: 'Q1', position: 0)
    quartile.options.create!(code: 'Q2', name_ru: 'Q2', name_en: 'Q2', position: 1)

    visit sessions.user_survey_path(@user_survey)
    expect(page).to have_no_css(".survey-cards[data-field-id='#{card.id}'] .bibtex-inline")
    within(".survey-cards[data-field-id='#{card.id}']") do
      click_button 'Добавить'
    end
    within(".survey-cards[data-field-id='#{card.id}'] .cards-items .card-item") do
      expect(find(".card-field[data-child-code='scopus_quartile']", visible: :all)[:class]).to include('condition-inactive')
      find("input[type=checkbox][name*='[values][#{systems.id}]'][value='Scopus']").check
      expect(find(".card-field[data-child-code='scopus_quartile']")[:class]).not_to include('condition-inactive')
      find("[name*='[values][#{quartile.id}]']").select('Q1')
    end
    click_button 'Отправить'

    expect(@user_survey.reload.state).to eq('submitted')
    item = @user_survey.survey_items.find_by!(survey_field_id: card.id)
    expect(item.values.find_by!(survey_field_id: systems.id).value).to eq(['Scopus'])
    expect(item.values.find_by!(survey_field_id: quartile.id).value).to eq('Q1')
  end

end
