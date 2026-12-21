# frozen_string_literal: true

module Core
  # Periodically imports SSH sessions from enabled clusters.
  class ImportSshSessionsWorker
    include Sidekiq::Worker
    sidekiq_options queue: :job, retry: false

    def perform(*cluster_ids)
      clusters_scope(cluster_ids).find_each do |cluster|
        Core::SshSessionsImporter.new(cluster).call
      end
    end

    private

    def clusters_scope(cluster_ids)
      if cluster_ids.present?
        Core::Cluster.where(id: cluster_ids)
      else
        Core::Cluster.where(ssh_sessions_enabled: true).where.not(ssh_sessions_synced_at: nil)
      end
    end
  end
end
