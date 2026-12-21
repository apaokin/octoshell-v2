# frozen_string_literal: true

require 'main_spec_helper'
require 'stringio'

module Core
  RSpec.describe SshSessionsImporter do
    let(:now) { Time.zone.parse('2026-12-09 12:00:00') }
    let(:since) { Time.zone.parse('2026-12-09 00:00:00') }
    let(:cluster) do
      create(:cluster, admin_login: 'octo', ssh_sessions_enabled: true)
    end
    let(:importer) { described_class.new(cluster, since: since, now: now) }

    def json_row(overrides = {})
      {
        'start' => '2026-12-09T10:00:00+03:00',
        'end' => '2026-12-09T10:30:00+03:00',
        'duration_s' => 1800,
        'user' => 'andrey',
        'ip' => '10.0.2.2',
        'port' => 41_716,
        'status' => 'closed',
        'reason' => 'disconnect',
        'accepted_pid' => 3722,
        'session_pid' => 3731,
        'method' => 'publickey'
      }.merge(overrides).to_json
    end

    def stub_report(*lines, stderr: '')
      allow(cluster).to receive(:execute).and_return([lines.join("\n"), stderr])
    end

    describe '#call' do
      it 'creates a session from report JSON' do
        stub_report(json_row)

        expect { importer.call }.to change(Core::SshSession, :count).by(1)

        session = Core::SshSession.last
        expect(session.cluster).to eq(cluster)
        expect(session.username).to eq('andrey')
        expect(session.client_ip).to eq('10.0.2.2')
        expect(session.client_port).to eq(41_716)
        expect(session.auth_method).to eq('publickey')
        expect(session.started_at).to eq(Time.zone.parse('2026-12-09T10:00:00+03:00'))
        expect(session.ended_at).to eq(Time.zone.parse('2026-12-09T10:30:00+03:00'))
        expect(session.status).to eq('closed')
        expect(session.reason).to eq('disconnect')
        expect(session.accepted_pid).to eq(3722)
        expect(session.session_pid).to eq(3731)
      end

      it 'treats an empty end as an open session' do
        stub_report(json_row('end' => '', 'status' => 'open', 'reason' => 'none'))

        importer.call

        session = Core::SshSession.last
        expect(session.ended_at).to be_nil
        expect(session).to be_open
      end

      it 'imports timeout, reboot and ambiguous statuses' do
        stub_report(
          json_row('user' => 'alice', 'port' => 40_001, 'status' => 'timeout', 'reason' => 'timeout'),
          json_row('user' => 'bob', 'port' => 40_002, 'status' => 'reboot', 'reason' => 'reboot'),
          json_row('user' => 'carol', 'port' => 40_003, 'status' => 'ambiguous',
                   'reason' => 'ambiguous', 'end' => '')
        )

        importer.call

        expect(Core::SshSession.pluck(:username, :status, :reason)).to contain_exactly(
          ['alice', 'timeout', 'timeout'],
          ['bob', 'reboot', 'reboot'],
          ['carol', 'ambiguous', 'ambiguous']
        )
        expect(Core::SshSession.find_by(username: 'carol').ended_at).to be_nil
      end

      it 'is idempotent and updates an open session when it closes' do
        stub_report(json_row('end' => '', 'status' => 'open', 'reason' => 'none'))
        importer.call

        session = Core::SshSession.find_by!(username: 'andrey')
        created_at = session.created_at

        stub_report(json_row('end' => '2026-12-09T10:45:00+03:00', 'reason' => 'session-close'))
        expect { importer.call }.not_to change(Core::SshSession, :count)

        session.reload
        expect(session.status).to eq('closed')
        expect(session.reason).to eq('session-close')
        expect(session.ended_at).to eq(Time.zone.parse('2026-12-09T10:45:00+03:00'))
        expect(session.created_at).to eq(created_at)
      end

      it 'ignores sessions of the cluster service account' do
        stub_report(json_row('user' => 'octo'))

        result = nil
        expect { result = importer.call }.not_to change(Core::SshSession, :count)
        expect(result).to include(imported: 0, ignored: 1)
      end

      it 'skips malformed and invalid rows but imports valid ones' do
        stub_report(
          '{not json',
          json_row('status' => 'unknown'),
          json_row('port' => nil),
          json_row('user' => 'alice')
        )

        result = importer.call

        expect(result).to include(imported: 1, skipped: 3)
        expect(Core::SshSession.pluck(:username)).to eq(['alice'])
      end

      it 'imports valid rows even when the report prints warnings to stderr' do
        stub_report(json_row, stderr: 'warning: disconnect without open session')
        allow(Rails.logger).to receive(:warn)

        expect { importer.call }.to change(Core::SshSession, :count).by(1)
        expect(Rails.logger).to have_received(:warn).with(/disconnect without open session/)
      end

      it 'updates sync timestamps and clears the previous error' do
        cluster.update_columns(ssh_sessions_sync_error: 'old error')
        stub_report(json_row)

        importer.call

        cluster.reload
        expect(cluster.ssh_sessions_synced_at).to eq(now)
        expect(cluster.ssh_sessions_sync_error).to be_nil
      end

      it 'does not update sync timestamps when the report fails' do
        cluster.update_columns(ssh_sessions_synced_at: since, ssh_sessions_sync_error: 'old error')
        allow(cluster).to receive(:execute).and_raise(Errno::ECONNREFUSED)

        expect { importer.call }.to raise_error(described_class::Error)

        cluster.reload
        expect(cluster.ssh_sessions_synced_at).to eq(since)
        expect(cluster.ssh_sessions_sync_error).to eq('old error')
      end

      it 'raises when the report is empty and stderr has an error' do
        allow(cluster).to receive(:execute).and_return(['', 'sudo: a password is required'])

        expect { importer.call }
          .to raise_error(described_class::Error, /sudo: a password is required/)
      end

      it 'accepts an empty report as a successful no-op' do
        allow(cluster).to receive(:execute).and_return(['', ''])

        expect(importer.call).to include(imported: 0, skipped: 0, ignored: 0)
        expect(cluster.reload.ssh_sessions_synced_at).to eq(now)
      end

      it 'treats warning-only stderr as a successful no-op when no sessions changed' do
        allow(cluster).to receive(:execute)
          .and_return(['', 'warning: disconnect without open session'])

        expect(importer.call).to include(imported: 0, skipped: 0, ignored: 0)
        expect(cluster.reload.ssh_sessions_synced_at).to eq(now)
      end

      it 'raises when logging is disabled for the cluster' do
        cluster.update!(ssh_sessions_enabled: false)

        expect { importer.call }
          .to raise_error(described_class::Error, /disabled/)
      end
    end

    describe '#import_io' do
      it 'imports JSON lines from an IO stream' do
        io = StringIO.new([json_row].join("\n"))

        result = nil
        expect { result = importer.import_io(io) }
          .to change(Core::SshSession, :count).by(1)
        expect(result).to include(imported: 1, skipped: 0, ignored: 0)
        expect(cluster.reload.ssh_sessions_synced_at).to eq(now)
      end
    end

    describe '#command' do
      it 'uses the Synchronizer script path and changed-since' do
        expect(importer.command).to include('/usr/octo/ssh-sessions-report')
        expect(importer.command).to include('--json')
        expect(importer.command).to include('--changed-since')
        expect(importer.command).to include('--scan-since')
        expect(importer.command).to include(since.iso8601)
      end

      it 'uses synced_at minus overlap when since is not given' do
        cluster.update_columns(ssh_sessions_synced_at: Time.zone.parse('2026-12-08 10:00:00'))
        importer = described_class.new(cluster, now: now)

        expect(importer.command)
          .to include((Time.zone.parse('2026-12-08 10:00:00') - 10.minutes).iso8601)
      end

      it 'scans from the earliest open session start' do
        open_session = create(:ssh_session, cluster: cluster, status: 'open',
                                              started_at: Time.zone.parse('2026-12-09 09:00:00'))
        cluster.update_columns(ssh_sessions_synced_at: 10.minutes.ago)
        importer = described_class.new(cluster, now: now)

        expect(importer.command)
          .to include("--scan-since #{open_session.reload.started_at.iso8601}")
      end

      it 'does not bound the scan for an initial import without an explicit since' do
        cluster.update_columns(ssh_sessions_synced_at: nil)
        importer = described_class.new(cluster, now: now)

        expect(importer.command).not_to include('--scan-since')
      end
    end
  end
end
