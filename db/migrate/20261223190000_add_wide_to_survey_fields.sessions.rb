class AddWideToSurveyFields < ActiveRecord::Migration[8.0]
  def change
    add_column :sessions_survey_fields, :wide, :boolean, default: false, null: false
  end
end
