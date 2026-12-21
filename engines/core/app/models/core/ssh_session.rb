# frozen_string_literal: true

# == Schema Information
#
# Table name: core_ssh_sessions
#
#  id            :bigint           not null, primary key
#  username      :string           not null
#  client_ip     :string           not null
#  client_port   :integer          not null
#  auth_method   :string
#  started_at    :datetime         not null
#  ended_at      :datetime
#  status        :string           not null
#  reason        :string           not null
#  accepted_pid  :integer
#  session_pid   :integer
#  cluster_id    :bigint           not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#
# Indexes
#
#  index_core_ssh_sessions_identity                     (cluster_id,username,client_ip,client_port,started_at) UNIQUE
#  index_core_ssh_sessions_on_cluster_id                (cluster_id)
#  index_core_ssh_sessions_on_cluster_id_and_started_at (cluster_id,started_at)
#  index_core_ssh_sessions_on_cluster_id_and_status     (cluster_id,status)
#

module Core
  # SSH session imported from a cluster access node.
  class SshSession < ApplicationRecord
    STATUSES = %w[open closed timeout reboot ambiguous stale].freeze
    REASONS = %w[
      disconnect connection-closed connection-reset received-disconnect
      session-close timeout reboot none ambiguous
    ].freeze
    REASON_STATUSES = {
      'disconnect' => 'closed',
      'connection-closed' => 'closed',
      'connection-reset' => 'closed',
      'received-disconnect' => 'closed',
      'session-close' => 'closed',
      'timeout' => 'timeout',
      'reboot' => 'reboot',
      'none' => 'open',
      'ambiguous' => 'ambiguous'
    }.freeze

    belongs_to :cluster, class_name: 'Core::Cluster', inverse_of: :ssh_sessions

    validates :username, :client_ip, :client_port, :started_at, :status, :reason, presence: true
    validates :status, inclusion: { in: STATUSES }

    scope :latest_first, -> { order(started_at: :desc) }

    paginates_per 50

    def self.versions_enabled
      false
    end

    def duration_seconds
      return if ended_at.blank? || status == 'reboot'

      (ended_at - started_at).to_i
    end

    def open?
      %w[open ambiguous].include?(status)
    end
  end
end
