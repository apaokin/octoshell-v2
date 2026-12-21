# frozen_string_literal: true

require 'main_spec_helper'

module Core
  RSpec.describe SshSession do
    let(:cluster) { create(:cluster) }
    let(:session) { create(:ssh_session, cluster: cluster) }

    describe 'validations' do
      it 'is valid with factory attributes' do
        expect(session).to be_valid
      end

      it 'requires username, client_ip, client_port, started_at, status and reason' do
        session.assign_attributes(username: nil, client_ip: nil, client_port: nil,
                                  started_at: nil, status: nil, reason: nil)

        expect(session).not_to be_valid
        expect(session.errors.attribute_names).to include(:username, :client_ip, :client_port,
                                                          :started_at, :status, :reason)
      end

      it 'rejects unknown statuses' do
        session.status = 'unknown'

        expect(session).not_to be_valid
        expect(session.errors[:status]).to be_present
      end
    end

    describe 'associations' do
      it 'belongs to a cluster' do
        expect(session.cluster).to eq(cluster)
      end

      it 'is destroyed with the cluster' do
        session
        expect { cluster.destroy! }.to change(described_class, :count).by(-1)
      end
    end

    describe '#duration_seconds' do
      it 'returns nil for an open session' do
        expect(session.duration_seconds).to be_nil
      end

      it 'returns the number of seconds for a closed session' do
        session = create(:ssh_session, :closed, started_at: Time.zone.parse('2026-12-09 10:00:00'),
                                                ended_at: Time.zone.parse('2026-12-09 10:30:00'))

        expect(session.duration_seconds).to eq(1800)
      end

      it 'returns nil for a reboot session' do
        session = create(:ssh_session, :reboot)

        expect(session.duration_seconds).to be_nil
      end
    end

    describe 'PaperTrail' do
      it 'is disabled for ssh sessions' do
        expect(described_class.versions_enabled).to be(false)
        session
        expect {
          session.update!(status: 'closed', reason: 'disconnect', ended_at: Time.current)
        }.not_to change(PaperTrail::Version, :count)
      end
    end

    describe '#open?' do
      it 'is true for open and ambiguous sessions' do
        expect(build(:ssh_session, status: 'open')).to be_open
        expect(build(:ssh_session, status: 'ambiguous')).to be_open
      end

      it 'is false for a closed session' do
        expect(build(:ssh_session, :closed)).not_to be_open
      end
    end
  end
end
