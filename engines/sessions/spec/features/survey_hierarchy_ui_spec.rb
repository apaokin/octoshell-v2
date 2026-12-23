require 'main_spec_helper'

feature 'Survey hierarchy UI' do
  background do
    @admin = create(:admin)
    @user = create(:user)
    @project = create(:project)
    @session = create(:session)
    @survey = @session.surveys.create!(name_ru: 'Опрос', name_en: 'Survey')
    @section = @survey.sections.create!(name_ru: 'Раздел 1', name_en: 'Section 1')
    @field = @survey.fields.create!(name_ru: 'Вопрос', name_en: 'Question', kind: 'string', section: @section)
    @semi_field = @survey.fields.create!(name_ru: 'Полуобязательный', name_en: 'Semi-required',
                                         kind: 'string', section: @section, semi_required: true)
    @card = @survey.fields.create!(name_ru: 'Публикации', name_en: 'Publications', kind: 'cards', section: @section)
    @card.children.create!(name_ru: 'Название', name_en: 'Title', kind: 'string', code: 'title', required: true)
    @card.children.create!(name_ru: 'Файл', name_en: 'File', kind: 'file', code: 'file', required: true)
  end

  scenario 'admin sees survey preview with sections and cards' do
    sign_in(@admin)
    visit sessions.admin_survey_path(@survey)
    expect(page.body).to include('Раздел 1')
    expect(page.body).to include('Вопрос')
    expect(page.body).to include('Публикации')
    expect(page.body).to include('Предпросмотр')
    expect(page.body).to include('Добавить')
  end

  scenario 'user sees survey navigation and card form' do
    user_survey = Sessions::UserSurvey.create!(user: @user, session: @session, survey: @survey,
                                               project: @project, state: 'filling')
    sign_in(@user)
    visit sessions.user_survey_path(user_survey)
    expect(page.body).to include('Разделы анкеты')
    expect(page.body).to include('Раздел 1')
    expect(page.body).to include('Вопрос')
    expect(page.body).to include('Публикации')
    expect(page.body).to include('Добавить')
    expect(page.body).to include("fields[#{@card.id}][items]")
    expect(page.body).to include('если оставить пустым, при сохранении спросим')
    expect(page.body).to include('required-star')
  end

  scenario 'admin sees survey field, section and catalog forms' do
    sign_in(@admin)
    visit sessions.new_admin_survey_survey_field_path(@survey)
    expect(page.body).to include('Код поля')
    expect(page.body).to include('Варианты ответа')
    expect(page.body).to include('Код варианта')
    visit sessions.new_admin_survey_survey_field_path(@survey, parent_id: @card.id, kind: 'ranking')
    expect(page.body).to include('Варианты ответа')
    visit sessions.new_admin_survey_survey_field_path(@survey, parent_id: @card.id, kind: 'link')
    expect(page.body).to include('url_prefix')
    visit sessions.new_admin_survey_survey_section_path(@survey)
    expect(page.body).to include('Название (RU)')
    visit sessions.edit_admin_survey_survey_section_path(@survey, @section)
    expect(page.body).to include('Редактирование раздела')
    expect(page.body).to include('Раздел 1')
    expect(page.body).to include('survey_section[name_ru]')
  end

  scenario 'user saves a card item with an attached file' do
    user_survey = Sessions::UserSurvey.create!(user: @user, session: @session, survey: @survey,
                                               project: @project, state: 'filling')
    card = @survey.fields.create!(name_ru: 'Статьи', name_en: 'Articles', kind: 'cards', section: @section)
    title = card.children.create!(name_ru: 'Название', name_en: 'Title', kind: 'string', code: 'title', required: true)
    file = card.children.create!(name_ru: 'Файл', name_en: 'File', kind: 'file', code: 'file', required: true)
    temp = Tempfile.new(['article', '.pdf'])
    temp.write('%PDF-1.4 test')
    temp.rewind
    upload = Rack::Test::UploadedFile.new(temp.path, 'application/pdf')
    sign_in(@user)
    visit sessions.user_survey_path(user_survey)
    page.driver.submit :patch, sessions.user_survey_path(user_survey), {
      fields: {
        @semi_field.id.to_s => 'заполнено',
        card.id.to_s => {
          present: '1',
          items: {
            '0' => {
              values: {
                title.id.to_s => 'Статья 1',
                file.id.to_s => upload
              }
            }
          }
        }
      }
    }
    expect(user_survey.reload.survey_items.where(survey_field_id: card.id).count).to eq(1)
    item = user_survey.survey_items.find_by!(survey_field_id: card.id)
    expect(item.values.find_by!(survey_field_id: title.id).value).to eq('Статья 1')
    expect(item.values.find_by!(survey_field_id: file.id).attachment.file).to be_present
  ensure
    temp&.close!
  end

  scenario 'admin manages sections, fields, options, publication block and template copy' do
    sign_in(@admin)
    page.driver.submit :post, sessions.admin_survey_survey_sections_path(@survey),
                       { survey_section: { name_ru: 'Новый раздел', name_en: 'New section', position: 5 } }
    new_section = @survey.sections.find_by!(name_ru: 'Новый раздел')

    page.driver.submit :post, sessions.admin_survey_survey_fields_path(@survey), {
      survey_field: {
        name_ru: 'Город', name_en: 'City', kind: 'select',
        section_id: new_section.id, position: 1,
        options_attributes: {
          '0' => { name_ru: 'Москва', name_en: 'Moscow', code: 'msk', position: 0, active: '1' }
        }
      }
    }
    field = @survey.fields.find_by!(name_ru: 'Город')
    expect(field.options.count).to eq(1)

    page.driver.submit :patch, sessions.admin_survey_survey_field_path(@survey, field), {
      survey_field: {
        name_ru: 'Город обновлён', name_en: 'City updated',
        options_attributes: {
          '0' => { id: field.options.first.id, name_ru: 'Москва', name_en: 'Moscow', code: 'msk', position: 0, active: '1' },
          '1' => { name_ru: 'Казань', name_en: 'Kazan', code: 'kzn', position: 1, active: '1' }
        }
      }
    }
    expect(field.reload.options.count).to eq(2)
    expect(field.name_ru).to eq('Город обновлён')

    page.driver.submit :post, sessions.create_publication_block_admin_survey_path(@survey), { section_id: new_section.id }
    expect(@survey.fields.roots.exists?(kind: 'cards')).to be true

    page.driver.submit :post, sessions.admin_session_surveys_path(@session),
                       { survey: { name_ru: 'Копия', name_en: 'Copy', template_survey_id: @survey.id } }
    copy = @session.surveys.find_by!(name_ru: 'Копия')
    expect(copy.sections.count).to eq(@survey.sections.count)
    expect(copy.root_fields.count).to eq(@survey.root_fields.count)
    expect(copy.fields.exists?(kind: 'cards')).to be true
  end

  scenario 'admin sees card answers in user survey page' do
    card = Sessions::PublicationPreset.new(@survey).create!
    title = card.children.find_by!(code: 'title')
    user_survey = Sessions::UserSurvey.create!(user: @user, session: @session, survey: @survey,
                                               project: @project, state: 'submitted')
    item = user_survey.survey_items.create!(field: card, position: 0)
    item.values.create!(field: title, value: 'Статья для админа')
    item.update!(citation: 'Иванов. Статья для админа')
    sign_in(@admin)
    visit sessions.admin_user_survey_path(user_survey)
    expect(page.body).to include('Статья для админа')
    expect(page.body).to include('Иванов. Статья для админа')
  end

  scenario 'server requires confirmation for empty semi-required fields' do
    user_survey = Sessions::UserSurvey.create!(user: @user, session: @session, survey: @survey,
                                               project: @project, state: 'filling')
    sign_in(@user)
    visit sessions.user_survey_path(user_survey)
    page.driver.submit :patch, sessions.user_survey_path(user_survey),
                       { fields: { @field.id.to_s => 'Ответ', @semi_field.id.to_s => '' } }
    expect(page.body).to include('Не заполнены поля, которые желательно заполнить')
    expect(user_survey.reload.values.find_by(survey_field_id: @semi_field.id)).to be_nil

    page.driver.submit :patch, sessions.user_survey_path(user_survey),
                       { fields: { @field.id.to_s => 'Ответ', @semi_field.id.to_s => '' },
                         confirm_missing: '1' }
    expect(user_survey.reload.values.find_by(survey_field_id: @field.id).value).to eq('Ответ')
  end
end
