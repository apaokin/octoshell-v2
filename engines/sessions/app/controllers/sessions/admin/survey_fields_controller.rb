# frozen_string_literal: true

module Sessions
  class Admin::SurveyFieldsController < Admin::ApplicationController
    def new
      @survey = Survey.find(params[:survey_id])
      @survey_field = @survey.fields.build(parent_id: params[:parent_id], section_id: params[:section_id],
                                           kind: params[:kind].presence || 'string')
      @survey_field.options.build
    end

    def create
      @survey = Survey.find(params[:survey_id])
      @survey_field = @survey.fields.build(survey_field_params)
      if @survey_field.save
        redirect_to [:admin, @survey]
      else
        render :new
      end
    end

    def edit
      @survey = Survey.find(params[:survey_id])
      @survey_field = @survey.fields.find(params[:id])
      @survey_field.options.build if @survey_field.options.empty?
    end

    def update
      @survey = Survey.find(params[:survey_id])
      @survey_field = @survey.fields.find(params[:id])
      if @survey_field.update(survey_field_params)
        redirect_to [:admin, @survey]
      else
        render :edit
      end
    end

    def destroy
      @survey = Survey.find(params[:survey_id])
      @survey_field = @survey.fields.find(params[:id])
      @survey_field.destroy!
      redirect_to [:admin, @survey]
    end

    def move
      @survey = Survey.find(params[:survey_id])
      @survey_field = @survey.fields.find(params[:id])
      scope = @survey.fields.where(parent_id: @survey_field.parent_id, section_id: @survey_field.section_id)
      ordered = scope.ordered.to_a
      index = ordered.index(@survey_field)
      target = params[:direction] == 'up' ? index - 1 : index + 1
      if index && target >= 0 && target < ordered.size
        other = ordered[target]
        old_position = @survey_field.position
        @survey_field.update_column(:position, other.position)
        other.update_column(:position, old_position)
      end
      redirect_to [:admin, @survey]
    end

    private

    def survey_field_params
      params.require(:survey_field).permit(
        *SurveyField.locale_columns(:name, :hint), :kind, :collection, :regexp, :max_values, :weight,
        :required, :semi_required, :entity, :strict_collection, :allow_custom, :parent_id, :section_id,
        :position, :code, :url_prefix, :wide, :condition_json, :required_when_json,
        :conditional_required_flag, settings: {},
                                       options_attributes: [:id, :code, *SurveyFieldOption.locale_columns(:name), :position, :active, :_destroy]
      )
    end
  end
end
