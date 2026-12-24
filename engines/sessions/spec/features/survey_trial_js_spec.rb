require 'main_spec_helper'
require 'tempfile'

feature 'Survey trial mode for administrators', js: true do
  background do
    @admin = create(:admin)
    @project = create(:project, title: 'Trial Project', state: 'active')
    @project.member_owner.update_column(:project_access_state, 'allowed')
    @user = create(:user, email: 'trial_user@example.com', password: '123456')
    @project.members.create!(user: @user, project_access_state: 'allowed')
    @session = Sessions::Session.create!(
      description_ru: 'Trial session', description_en: 'Trial session',
      motivation_ru: 'Trial motivation', motivation_en: 'Trial motivation',
      receiving_to: Date.tomorrow, state: 'pending', started_at: Time.zone.now
    )
    @session.involved_projects << @project
    @survey = @session.surveys.create!(name_ru: 'Trial Survey', name_en: 'Trial Survey')
    @section = @survey.sections.create!(name_ru: 'Раздел', name_en: 'Section')
    @card = Sessions::PublicationPreset.new(@survey, section: @section).create!
    @tempfile = Tempfile.new(['trial_article', '.pdf'])
    @tempfile.write('%PDF-1.4 trial')
    @tempfile.rewind
    sign_in(@admin)
  end

  after do
    @tempfile&.close!
  end

  scenario 'admin parses the Lomonosov bibtex into a specific article card in trial mode' do
    card = @survey.fields.create!(
      name_ru: 'Публикации', name_en: 'Publications', kind: 'cards', section: @section,
      code: 'publications_demo', settings: { 'bibtex_import' => true }
    )
    card.children.create!(name_ru: 'Загрузка из BibTeX', name_en: 'Load from BibTeX',
                          kind: 'bibtex', code: 'bibtex_import', position: 0)
    bibliography = card.children.create!(name_ru: 'Библиографическое описание', name_en: 'Bibliography',
                                         kind: 'text', code: 'bibliography', wide: true, position: 1)
    card.children.create!(name_ru: 'Ссылка на ИСТИНу', name_en: 'ISTINA', kind: 'link',
                          code: 'istina_url', wide: true, position: 2)
    card.children.create!(name_ru: 'Файл статьи (PDF)', name_en: 'Article file', kind: 'file',
                          code: 'article_file', required: true, wide: true, position: 3)
    bibtex_path = Rails.root.join('Supercomputer-Lomonosov-2-Large-Scale-Deep-Monitoring-and-Fi.bib')

    visit sessions.try_admin_survey_path(@survey)
    within(".survey-cards[data-field-id='#{card.id}']") do
      click_button 'Добавить'
    end
    within(".survey-cards[data-field-id='#{card.id}'] .cards-items .card-item") do
      find('.bibtex-inline .bibtex-file').set(bibtex_path.to_s)
      find('.bibtex-inline .bibtex-import-btn').click
      expect(find("[name*='[values][#{bibliography.id}]']", wait: 10).value).to include('Supercomputer Lomonosov-2')
      expect(find("[name*='[values][#{bibliography.id}]']").value).to include('10.14529/jsfi190201')
    end
  end

  scenario 'admin fills a survey with cards and BibTeX without saving results' do
    visit sessions.admin_survey_path(@survey)
    click_link 'Пройти опрос без сохранения'
    expect(page.body).to include('Это тренировочный проход')
    expect(page).to have_css('.survey-sidebar')
    expect(page.body).to include('Разделы анкеты')

    title = @card.children.find_by!(code: 'title')
    author = @card.children.find_by!(code: 'author')
    file = @card.children.find_by!(code: 'article_file')
    istina = @card.children.find_by!(code: 'istina_url')
    ack = @card.children.find_by!(code: 'acknowledgement_page')

    find('.bibtex-block-import .bibtex-text').set(
      "@article{trial, author={Иванов И.}, title={Пробная статья}, journal={Журнал}, year={2024}}"
    )
    find('.bibtex-block-import .bibtex-import-btn').click
    expect(page).to have_css('.cards-items .card-item', count: 1)
    within('.cards-items .card-item') do
      expect(find("[name*='[values][#{title.id}]']").value).to eq('Пробная статья')
      expect(find("[name*='[values][#{author.id}]']").value).to include('Иванов')
      find("[name*='[values][#{istina.id}]']").set('https://istina.msu.ru/publications/1')
      find("[name*='[values][#{ack.id}]']").set('5')
      find("input[type=file][name*='[values][#{file.id}]']").set(@tempfile.path)
    end

    user_surveys_count = Sessions::UserSurvey.count
    items_count = Sessions::SurveyItem.count
    click_button 'Проверить ответы'

    expect(page).to have_content('Результаты не сохранены в базе')
    expect(page).to have_content('Пробная статья')
    expect(Sessions::UserSurvey.count).to eq(user_surveys_count)
    expect(Sessions::SurveyItem.count).to eq(items_count)
  end
end
