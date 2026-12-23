class AddSurveyHierarchyAndCards < ActiveRecord::Migration[8.0]
  class SurveyFieldOptionMigration < ActiveRecord::Base
    self.table_name = "sessions_survey_field_options"
  end

  def up
    add_column :sessions_survey_fields, :parent_id, :integer
    add_column :sessions_survey_fields, :section_id, :integer
    add_column :sessions_survey_fields, :position, :integer, default: 0, null: false
    add_column :sessions_survey_fields, :code, :string
    add_column :sessions_survey_fields, :semi_required, :boolean, default: false, null: false
    add_column :sessions_survey_fields, :allow_custom, :boolean, default: false, null: false
    add_column :sessions_survey_fields, :url_prefix, :string
    add_column :sessions_survey_fields, :settings, :jsonb, default: {}, null: false
    add_index :sessions_survey_fields, :parent_id
    add_index :sessions_survey_fields, :section_id
    add_index :sessions_survey_fields, [:survey_id, :parent_id, :code], unique: true,
              name: "index_sessions_survey_fields_on_survey_parent_code",
              where: "code IS NOT NULL"

    create_table :sessions_survey_sections do |t|
      t.integer :survey_id, null: false
      t.integer :parent_id
      t.integer :position, default: 0, null: false
      t.string :code
      t.string :name_ru
      t.string :name_en
      t.text :description_ru
      t.text :description_en
      t.timestamps
    end
    add_index :sessions_survey_sections, :survey_id
    add_index :sessions_survey_sections, :parent_id
    add_index :sessions_survey_sections, [:survey_id, :code], unique: true,
              where: "code IS NOT NULL"

    create_table :sessions_survey_field_options do |t|
      t.integer :survey_field_id, null: false
      t.string :code
      t.string :name_ru
      t.string :name_en
      t.integer :position, default: 0, null: false
      t.boolean :active, default: true, null: false
      t.timestamps
    end
    add_index :sessions_survey_field_options, :survey_field_id
    add_index :sessions_survey_field_options, [:survey_field_id, :code], unique: true,
              name: "index_sessions_survey_field_options_on_field_and_code",
              where: "code IS NOT NULL"

    create_table :sessions_survey_items do |t|
      t.integer :user_survey_id, null: false
      t.integer :survey_field_id, null: false
      t.integer :position, default: 0, null: false
      t.text :citation
      t.text :raw_bibtex
      t.timestamps
    end
    add_index :sessions_survey_items, [:user_survey_id, :survey_field_id],
              name: "index_sessions_survey_items_on_user_survey_and_field"

    create_table :sessions_survey_item_values do |t|
      t.integer :survey_item_id, null: false
      t.integer :survey_field_id, null: false
      t.text :value
      t.string :reference_type
      t.integer :reference_id
      t.timestamps
    end
    add_index :sessions_survey_item_values, [:survey_item_id, :survey_field_id], unique: true,
              name: "index_sessions_survey_item_values_on_item_and_field"
    add_index :sessions_survey_item_values, [:reference_type, :reference_id],
              name: "index_sessions_survey_item_values_on_reference"

    create_table :sessions_survey_attachments do |t|
      t.integer :survey_item_value_id, null: false
      t.string :file
      t.string :original_filename
      t.string :content_type
      t.integer :file_size
      t.timestamps
    end
    add_index :sessions_survey_attachments, :survey_item_value_id,
              name: "index_sessions_survey_attachments_on_item_value"

    migrate_legacy_fields
  end

  def down
    drop_table :sessions_survey_attachments
    drop_table :sessions_survey_item_values
    drop_table :sessions_survey_items
    drop_table :sessions_survey_field_options
    drop_table :sessions_survey_sections
    remove_index :sessions_survey_fields, name: "index_sessions_survey_fields_on_survey_parent_code"
    remove_index :sessions_survey_fields, :section_id
    remove_index :sessions_survey_fields, :parent_id
    remove_column :sessions_survey_fields, :settings
    remove_column :sessions_survey_fields, :url_prefix
    remove_column :sessions_survey_fields, :allow_custom
    remove_column :sessions_survey_fields, :semi_required
    remove_column :sessions_survey_fields, :code
    remove_column :sessions_survey_fields, :position
    remove_column :sessions_survey_fields, :section_id
    remove_column :sessions_survey_fields, :parent_id
  end

  private

  def select_all(sql)
    ActiveRecord::Base.connection.select_all(sql)
  end

  def migrate_legacy_fields
    execute <<~SQL.squish
      UPDATE sessions_survey_fields
      SET position = COALESCE(weight, 0),
          allow_custom = (kind IN ('select', 'radio', 'mselect') AND COALESCE(strict_collection, FALSE) = FALSE)
    SQL

    rows = select_all("SELECT id, collection FROM sessions_survey_fields WHERE collection IS NOT NULL AND collection <> ''").to_a
    locale_count = I18n.available_locales.size
    now = Time.current
    option_rows = []

    rows.each do |row|
      lines = row["collection"].to_s.each_line.map(&:strip).reject(&:blank?)
      translated = lines.any? && lines.all? { |line| line.split("|").count == locale_count }
      lines.each_with_index do |line, index|
        name_ru, name_en = if translated
                             parts = line.split("|")
                             [parts[0], parts[1]]
                           else
                             [line, line]
                           end
        option_rows << {
          survey_field_id: row["id"].to_i, code: nil, name_ru: name_ru, name_en: name_en,
          position: index, active: true, created_at: now, updated_at: now
        }
      end
    end

    option_rows.each_slice(500) do |batch|
      SurveyFieldOptionMigration.insert_all!(batch)
    end
  end
end
