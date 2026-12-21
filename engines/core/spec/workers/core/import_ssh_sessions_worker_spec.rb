# frozen_string_literal: true

require 'main_spec_helper'

RSpec.describe Core::ImportSshSessionsWorker do
  describe '#perform' do
    let!(:enabled_cluster) do
      create(:cluster, ssh_sessions_enabled: true, ssh_sessions_synced_at: 1.hour.ago)
    end
    let!(:unsynced_cluster) do
      create(:cluster, ssh_sessions_enabled: true, ssh_sessions_synced_at: nil)
    end
    let!(:disabled_cluster) { create(:cluster, ssh_sessions_enabled: false) }

    it 'imports only enabled clusters that already synced successfully' do
      imported = []
      allow(Core::SshSessionsImporter).to receive(:new) do |cluster|
        imported << cluster.id
        instance_double(Core::SshSessionsImporter, call: { imported: 0 })
      end

      described_class.new.perform

      expect(imported).to contain_exactly(enabled_cluster.id)
    end

    it 'imports explicitly passed clusters even if they are disabled or unsynced' do
      imported = []
      allow(Core::SshSessionsImporter).to receive(:new) do |cluster|
        imported << cluster.id
        instance_double(Core::SshSessionsImporter, call: { imported: 0 })
      end

      described_class.new.perform(disabled_cluster.id, unsynced_cluster.id)

      expect(imported).to contain_exactly(disabled_cluster.id, unsynced_cluster.id)
    end

    it 'raises importer errors instead of swallowing them' do
      other_cluster = create(:cluster, ssh_sessions_enabled: true)
      bad_importer = instance_double(Core::SshSessionsImporter)
      good_importer = instance_double(Core::SshSessionsImporter, call: { imported: 0 })

      allow(bad_importer).to receive(:call).and_raise(Core::SshSessionsImporter::Error, 'boom')
      allow(Core::SshSessionsImporter).to receive(:new).with(enabled_cluster).and_return(bad_importer)
      allow(Core::SshSessionsImporter).to receive(:new).with(other_cluster).and_return(good_importer)

      expect { described_class.new.perform(enabled_cluster.id, other_cluster.id) }
        .to raise_error(Core::SshSessionsImporter::Error, 'boom')
      expect(good_importer).not_to have_received(:call)
    end
  end
end
