# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reports::CatalogImpact do
  let(:company) { create(:company) }
  let(:kept) { create(:probe, category: "garak", name: "kept") }
  let(:lost) { create(:probe, category: "garak", name: "lost") }
  let(:catalog) do
    { "probes" => { "kept" => { "active" => true, "guid" => kept.guid },
      "lost" => { "active" => false, "guid" => lost.guid } } }
  end

  before do
    allow_any_instance_of(Scan).to receive(:create_reports)
    allow(ValidateTargetJob).to receive(:perform_later)
  end

  def create_plan(tenant, probes, scheduled: false)
    ActsAsTenant.with_tenant(tenant) do
      create(:scan, company: tenant, targets: [ create(:target, company: tenant) ], probes: probes,
        recurrence: scheduled ? IceCube::Rule.daily.to_hash.to_json : nil)
    end
  end

  it "flags a mixed schedule without changing it or exposing another company" do
    mixed = create_plan(company, [ kept, lost ], scheduled: true)
    create_plan(company, [ kept ])
    create_plan(create(:company), [ lost ])
    ActsAsTenant.with_tenant(company) do
      expect(described_class.call(catalog)).to eq([ { scan_id: mixed.id, scheduled: true, unavailable_ids: [ lost.id ], changed_ids: [] } ])
      expect(mixed.reload.probe_ids).to match_array([ kept.id, lost.id ])
      expect(mixed).to be_scheduled
      expect(lost.reload).to be_enabled
    end
  end

  it "flags automatic expansion for both scheduled and unscheduled plans without writing" do
    plans = [ false, true ].map { |scheduled| create_plan(company, [ kept ], scheduled: scheduled) }
    ActsAsTenant.with_tenant(company) do
      plans.each { |plan| plan.update_column(:auto_update_generic, true) }
      expect(described_class.call(catalog)).to match_array(plans.map do |plan|
        { scan_id: plan.id, scheduled: plan.scheduled?, unavailable_ids: [], changed_ids: [], auto_update_generic: true, predicted_additions: 0 }
      end)
      plans.each { |plan| expect(plan.reload.probe_ids).to eq([ kept.id ]) }
    end
  end

  it "counts legacy additions without disclosing names or counting inactive or selected tests" do
    ActsAsTenant.with_tenant(company) do
      plan = create_plan(company, [ kept ], scheduled: true)
      plan.reload.update!(auto_update_generic: true)
      create(:probe, source: "0din", category: "0din", name: "Local")
      create(:probe, source: "0din", category: "0din", name: "LocalCM")
      create(:probe, source: "0din", category: "0din", name: "Old", created_at: 3.days.ago)
      create(:probe, category: "garak", name: "Returning", enabled: false)
      %w[Returning New].each { |name| catalog["probes"][name] = { "active" => true, "guid" => SecureRandom.uuid } }
      DataSyncVersion.create!(sync_type: "probes", file_path: "old", file_checksum: "legacy", synced_at: Time.current,
        metadata: { "sync_start" => 2.days.ago.iso8601 })
      expect(described_class.call(catalog).sole.fetch(:predicted_additions)).to eq(3)
      expect(plan.reload.probe_ids).to eq([ kept.id ])
    end
  end

  it "flags removed and replaced identities, even if the selection itself is unchanged" do
    plan = create_plan(company, [ kept, lost ])
    catalog["probes"].delete("lost")
    catalog["probes"]["kept"]["guid"] = "replacement"
    ActsAsTenant.with_tenant(company) do
      expect(described_class.call(catalog)).to eq([ { scan_id: plan.id, scheduled: false, unavailable_ids: [ lost.id ], changed_ids: [ kept.id ] } ])
    end
  end

  it "does not produce a clean bill of health for missing scope or invalid metadata" do
    ActsAsTenant.without_tenant { expect { described_class.call(catalog) }.to raise_error(ArgumentError) }
    ActsAsTenant.with_tenant(company) do
      expect { described_class.call(catalog.merge("errors" => [ "incomplete" ])) }.to raise_error(ArgumentError)
      catalog["probes"]["kept"].delete("active")
      expect { described_class.call(catalog) }.to raise_error(ArgumentError)
    end
  end
end
