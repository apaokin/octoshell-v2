# frozen_string_literal: true

module Sessions
  class UserSurveysController < Sessions::ApplicationController
    layout 'layouts/sessions/user'

    def index
      @search = if current_user
                  current_user.surveys.ransack(params[:q] || default_index_params)
                else
                  Sessions::UserSurvey.none
                end
      @surveys = @search.result(distinct: true).page(params[:page])
    end

    def accept
      @survey = get_survey(params[:user_survey_id])
      if @survey.accept
        @survey.save
        redirect_to @survey
      else
        redirect_to user_surveys_path, alert: @survey.errors.full_messages.join('; ')
      end
    end

    def show
      @survey = get_survey(params[:id])
    end

    def update
      @survey = get_survey(params[:id])
      response = Sessions::SurveyResponse.new(@survey, survey_fields)
      if response.save
        @survey.save
        redirect_to @survey
      else
        render :show
      end
    end

    def edit
      @survey = get_survey(params[:id])
      @survey.edit!
      @survey.save
      redirect_to @survey
    end

    def submit
      @survey = get_survey(params[:user_survey_id])
      response = Sessions::SurveyResponse.new(@survey, survey_fields)
      if response.save
        @survey.reload
        @survey.submit!
        @survey.save!
        redirect_to @survey
      else
        render :show
      end
    end

    def bibtex_preview
      @survey = get_survey(params[:id])
      field = @survey.survey.fields.roots.find_by(id: params[:field_id], kind: 'cards')
      if field.nil?
        render json: { entries: [], errors: [t('.field_not_found')] }, status: :unprocessable_entity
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
      @survey = get_survey(params[:id])
      field = @survey.survey.fields.roots.find_by(id: params[:field_id], kind: 'cards')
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

    private

    def get_survey(id)
      current_user ? current_user.surveys.find(id) : Sessions::UserSurvey.null
    end

    def survey_fields
      params[:fields] || {}
    end

    def default_index_params
      params = {}
      if (s = Session.current)
        params[:session_id_eq] = s.id
      end
      params
    end
  end
end
