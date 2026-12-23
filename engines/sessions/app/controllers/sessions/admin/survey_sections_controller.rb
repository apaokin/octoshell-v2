# frozen_string_literal: true

module Sessions
  class Admin::SurveySectionsController < Admin::ApplicationController
    def new
      @survey = Survey.find(params[:survey_id])
      @survey_section = @survey.sections.build(parent_id: params[:parent_id])
    end

    def create
      @survey = Survey.find(params[:survey_id])
      @survey_section = @survey.sections.build(section_params)
      if @survey_section.save
        redirect_to [:admin, @survey]
      else
        render :new
      end
    end

    def edit
      @survey = Survey.find(params[:survey_id])
      @survey_section = @survey.sections.find(params[:id])
    end

    def update
      @survey = Survey.find(params[:survey_id])
      @survey_section = @survey.sections.find(params[:id])
      if @survey_section.update(section_params)
        redirect_to [:admin, @survey]
      else
        render :edit
      end
    end

    def destroy
      @survey = Survey.find(params[:survey_id])
      @survey.sections.find(params[:id]).destroy!
      redirect_to [:admin, @survey]
    end

    def move
      @survey = Survey.find(params[:survey_id])
      @survey_section = @survey.sections.find(params[:id])
      move_record(@survey_section, @survey.sections.where(parent_id: @survey_section.parent_id), params[:direction])
      redirect_to [:admin, @survey]
    end

    private

    def section_params
      params.require(:survey_section).permit(*SurveySection.locale_columns(:name, :description),
                                             :parent_id, :position, :code)
    end

    def move_record(record, scope, direction)
      ordered = scope.ordered.to_a
      index = ordered.index(record)
      return unless index

      target = direction == 'up' ? index - 1 : index + 1
      return if target.negative? || target >= ordered.size

      other = ordered[target]
      record_position = record.position
      record.update_column(:position, other.position)
      other.update_column(:position, record_position)
    end
  end
end
