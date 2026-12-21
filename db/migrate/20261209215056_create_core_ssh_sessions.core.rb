# frozen_string_literal: true

# This migration comes from core (originally 20261209120000)
class CreateCoreSshSessions < ActiveRecord::Migration[8.0]
  def change
    create_table :core_ssh_sessions do |t|
      t.references :cluster, null: false, foreign_key: { to_table: :core_clusters }
      t.string :username, null: false
      t.string :client_ip, null: false
      t.integer :client_port, null: false
      t.string :auth_method
      t.datetime :started_at, null: false
      t.datetime :ended_at
      t.string :status, null: false
      t.string :reason, null: false
      t.integer :accepted_pid
      t.integer :session_pid
      t.timestamps
    end

    add_index :core_ssh_sessions, %i[cluster_id username client_ip client_port started_at],
              unique: true, name: 'index_core_ssh_sessions_identity'
    add_index :core_ssh_sessions, %i[cluster_id started_at]
    add_index :core_ssh_sessions, %i[cluster_id status]
  end
end
