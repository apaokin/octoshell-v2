# frozen_string_literal: true

# This migration comes from core (originally 20261209120100)
class AddSshSessionsToCoreClusters < ActiveRecord::Migration[8.0]
  def change
    add_column :core_clusters, :ssh_sessions_enabled, :boolean, default: false, null: false
    add_column :core_clusters, :ssh_sessions_synced_at, :datetime
    add_column :core_clusters, :ssh_sessions_sync_error, :text
  end
end
