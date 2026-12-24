# frozen_string_literal: true

module Sessions
  class Admin::SurveysController < Admin::ApplicationController
    def new
      @session = Session.find(params[:session_id])
      @survey = @session.surveys.build
      @template_surveys = Survey.includes(:session).group_by { |s| s.session&.description }
    end

    def edit
      @survey = Survey.find params[:id]
      @session = @survey.session
    end

    def update
      @survey = Survey.find params[:id]
      @session = @survey.session
      if @survey.update survey_params
        redirect_to [:admin, @survey]
      else
        render :edit
      end
    end

    def create
      @session = Session.find(params[:session_id])
      @survey = @session.surveys.new(survey_params)
      if params[:survey][:template_survey_id].present?
        @template_survey = Survey.find(params[:survey][:template_survey_id])
        if @survey.save
          Sessions::SurveyDuplicator.new(@template_survey, @survey).call!
          redirect_to [:admin, @survey]
        else
          @template_surveys = Survey.includes(:session).group_by { |s| s.session&.description }
          render :new
        end
      elsif @survey.save
        redirect_to [:admin, @survey]
      else
        @template_surveys = Survey.includes(:session).group_by { |s| s.session&.description }
        render :new
      end
    end

    def show
      @survey = Survey.find(params[:id])
      @sections = @survey.sections.ordered
      @root_fields = @survey.root_fields.includes(:options, children: [:options])
    end

    def try
      @survey = Survey.find(params[:id])
      @trial_survey = build_trial_survey
      prepare_trial_context
      render :try
    end

    def try_submit
      @survey = Survey.find(params[:id])
      @trial_survey = build_trial_survey
      html = nil
      begin
        save_trial_record(@trial_survey)
        @trial_survey.fill_fields
        response = Sessions::SurveyResponse.new(@trial_survey, params[:fields] || {})
        if response.save
          @trial_survey.reload
          prepare_trial_context
          html = render_to_string(:try_result)
        else
          prepare_trial_context
          html = render_to_string(:try)
        end
      rescue ActiveRecord::RecordInvalid => e
        @trial_survey.errors.add(:base, e.message)
        prepare_trial_context
        html = render_to_string(:try)
      ensure
        cleanup_trial_survey(@trial_survey)
      end
      render html: html.html_safe
    end

    def bibtex_preview
      @survey = Survey.find(params[:id])
      field = @survey.fields.roots.find_by(id: params[:field_id], kind: 'cards')
      if field.nil?
        render json: { entries: [], errors: [t('sessions.user_surveys.bibtex_preview.field_not_found')] },
               status: :unprocessable_entity
        return
      end
      text = if params[:file].respond_to?(:tempfile)
               params[:file].tempfile.read
             else
               params[:bibtex].to_s
             end
      render json: Sessions::BibtexPreview.new(field, text).to_h
    end

    def doi_lookup
      @survey = Survey.find(params[:id])
      field = @survey.fields.roots.find_by(id: params[:field_id], kind: 'cards')
      if field.nil?
        render json: { error: 'field_not_found' }, status: :unprocessable_entity
        return
      end
      render json: Sessions::DoiMetadata.new.lookup_for_field(field, params[:doi])
    rescue Sessions::DoiMetadata::Error => e
      render json: { error: e.code, provider: e.provider,
                     provider_name: Sessions::DoiMetadata.provider_label(e.provider),
                     retry_after: e.retry_after }, status: :unprocessable_entity
    end

    def create_publication_block
      @survey = Survey.find(params[:id])
      section = params[:section_id].present? ? @survey.sections.find_by(id: params[:section_id]) : nil
      PublicationPreset.new(@survey, section: section).create!
      redirect_to [:admin, @survey], notice: t('sessions.admin.surveys.publication_block_created')
    end

    def destroy
      survey = Survey.find(params[:id])
      survey.destroy
      redirect_to [:admin, survey.session]
    end

    private

    def build_trial_survey
      project = @survey.session.involved_projects.first || Core::Project.first
      Sessions::UserSurvey.new(
        user: current_user, session: @survey.session, survey: @survey, project: project, state: 'filling'
      )
    end

    def save_trial_record(user_survey)
      if user_survey.project.present?
        user_survey.save!
      else
        user_survey.save!(validate: false)
      end
    end

    def prepare_trial_context
      @sections = @survey.sections.ordered
      @root_fields = @survey.root_fields.includes(:options, children: [:options])
      @bibtex_preview_url = bibtex_preview_admin_survey_path(@survey)
      @doi_lookup_url = doi_lookup_admin_survey_path(@survey)
    end

    def cleanup_trial_survey(user_survey)
      return unless user_survey

      paths = []
      if user_survey.persisted?
        user_survey.survey_items.includes(values: :attachment).each do |item|
          item.values.each do |value|
            attachment = value.attachment
            paths << attachment.file.path if attachment&.file&.present?
          end
        end
        user_survey.destroy
      end
      paths.each { |path| File.delete(path) if File.exist?(path) }
    rescue StandardError => e
      Rails.logger.warn("Survey trial cleanup error: #{e.message}")
    end

    def survey_params
      params.require(:survey).permit(*Survey.locale_columns(:name), :only_for_project_owners)
    end
  end
end
