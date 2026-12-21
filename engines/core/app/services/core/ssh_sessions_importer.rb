# frozen_string_literal: true

require 'json'
require 'shellwords'
require 'timeout'
module Core
  # Imports SSH sessions from the host-side ssh-sessions-report script.
  # rubocop:disable Metrics/ClassLength, Metrics/AbcSize, Metrics/MethodLength, Metrics/CyclomaticComplexity
  class SshSessionsImporter
    Error = Class.new(StandardError)

    REPORT_PATH = '/usr/octo/ssh-sessions-report'
    INITIAL_LOOKBACK = 30.days
    OVERLAP = 10.minutes
    SSH_TIMEOUT = 120
    INITIAL_SSH_TIMEOUT = 600
    BATCH_SIZE = 1000

    def initialize(cluster, since: nil, now: Time.current)
      @cluster = cluster
      @since = since
      @now = now
    end

    def call
      raise Error, 'SSH session logging is disabled for this cluster' unless @cluster.ssh_sessions_enabled?

      stdout, stderr = execute_report
      fatal_errors = fatal_stderr(stderr)

      if stdout.blank?
        raise Error, fatal_errors.join("\n") if fatal_errors.present?

        log_report_warnings(stderr)
        return finish(imported: 0, skipped: 0, ignored: 0)
      end

      log_report_warnings(stderr)

      rows, skipped, ignored = parse_rows(stdout)
      rows = unique_rows(rows)
      persist(rows)

      finish(imported: rows.size, skipped: skipped, ignored: ignored)
    rescue Error
      raise
    rescue StandardError => e
      raise Error, "#{e.class}: #{e.message}"
    end

    def import_io(io)
      raise Error, 'SSH session logging is disabled for this cluster' unless @cluster.ssh_sessions_enabled?

      imported = 0
      skipped = 0
      ignored = 0
      batch = []

      io.each_line do |line|
        line = line.strip
        next if line.empty?

        result = parse_line(line)
        if result == :ignored
          ignored += 1
        elsif result == :skipped
          skipped += 1
        else
          batch << result
          if batch.size >= BATCH_SIZE
            imported += persist_batch(batch)
            batch = []
          end
        end
      end

      imported += persist_batch(batch)
      finish(imported: imported, skipped: skipped, ignored: ignored)
    end

    def command
      parts = [
        "sudo -n #{REPORT_PATH}",
        '--json',
        "--changed-since #{Shellwords.escape(since.iso8601)}"
      ]
      parts << "--scan-since #{Shellwords.escape(scan_since.iso8601)}" if scan_since
      parts.join(' ')
    end

    private

    def since
      @since || (@cluster.ssh_sessions_synced_at || INITIAL_LOOKBACK.ago) - OVERLAP
    end

    def scan_since
      return @scan_since if defined?(@scan_since)

      @scan_since = if @cluster.ssh_sessions_synced_at.nil?
                      @since
                    else
                      open_sessions = @cluster.ssh_sessions.where(status: %w[open ambiguous])
                      open_start = open_sessions.minimum(:started_at)
                      [since, open_start].compact.min
                    end
    end

    def execute_report
      Timeout.timeout(ssh_timeout) { @cluster.execute(command) }
    rescue Timeout::Error
      raise Error, "SSH sessions report timed out after #{ssh_timeout} seconds"
    end

    def ssh_timeout
      @cluster.ssh_sessions_synced_at ? SSH_TIMEOUT : INITIAL_SSH_TIMEOUT
    end

    def fatal_stderr(stderr)
      stderr.to_s.lines.map(&:strip)
            .reject { |line| line.blank? || line.start_with?('warning:') }
    end

    def log_report_warnings(stderr)
      return if stderr.blank?

      Rails.logger.warn("[Core::SshSessionsImporter] cluster=#{@cluster.id}: #{stderr}")
    end

    def parse_rows(stdout)
      rows = []
      skipped = 0
      ignored = 0

      stdout.each_line do |line|
        line = line.strip
        next if line.empty?

        result = parse_line(line)
        if result == :ignored
          ignored += 1
        elsif result == :skipped
          skipped += 1
        else
          rows << result
        end
      end

      [rows, skipped, ignored]
    end

    def parse_line(line)
      row = JSON.parse(line)
      return :ignored if row['user'].to_s == @cluster.admin_login

      build_attributes(row) || :skipped
    rescue JSON::ParserError, ArgumentError, TypeError
      :skipped
    end

    def build_attributes(row)
      status = row['status'].to_s
      return unless Core::SshSession::STATUSES.include?(status)

      username = row['user'].to_s
      client_ip = row['ip'].to_s
      client_port = row['port']
      started_at = Time.zone.parse(row['start'].to_s)
      reason = row['reason'].to_s

      return if username.blank? || client_ip.blank? || client_port.blank?
      return if started_at.nil? || reason.blank?

      {
        cluster_id: @cluster.id,
        username: username,
        client_ip: client_ip,
        client_port: client_port.to_i,
        auth_method: row['method'].presence,
        started_at: started_at,
        ended_at: parse_optional_time(row['end']),
        status: status,
        reason: reason,
        accepted_pid: optional_integer(row['accepted_pid']),
        session_pid: optional_integer(row['session_pid']),
        created_at: @now,
        updated_at: @now
      }
    rescue ArgumentError
      nil
    end

    def parse_optional_time(value)
      return if value.blank?

      Time.zone.parse(value.to_s)
    rescue ArgumentError
      nil
    end

    def optional_integer(value)
      return if value.blank?

      value.to_i
    end

    def unique_rows(rows)
      rows.uniq do |row|
        row.values_at(:cluster_id, :username, :client_ip, :client_port, :started_at)
      end
    end

    def persist(rows)
      rows.each_slice(BATCH_SIZE) do |batch|
        Core::SshSession.upsert_all(
          batch,
          unique_by: :index_core_ssh_sessions_identity,
          record_timestamps: false,
          update_only: %i[ended_at status reason auth_method accepted_pid session_pid updated_at]
        )
      end
    end

    def persist_batch(batch)
      return 0 if batch.empty?

      rows = unique_rows(batch)
      persist(rows)
      rows.size
    end

    def finish(stats)
      @cluster.update_columns(ssh_sessions_synced_at: @now, ssh_sessions_sync_error: nil)
      stats
    end
  end
  # rubocop:enable Metrics/ClassLength, Metrics/AbcSize, Metrics/MethodLength, Metrics/CyclomaticComplexity
end
