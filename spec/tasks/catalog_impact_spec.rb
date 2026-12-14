# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "reports:catalog_impact" do
  let(:task) { Rake::Task["reports:catalog_impact"] }

  before do
    load Rails.root.join("lib/tasks/catalog_impact.rake") unless Rake::Task.task_defined?("reports:catalog_impact")
    allow_any_instance_of(Scan).to receive(:create_reports)
    allow(ValidateTargetJob).to receive(:perform_later)
  end

  it "refuses writable sessions" do
    expect { task.execute }.to raise_error(SystemExit, /read-only/)
  end

  context "in a read-only session" do
    before do
      allow(Reports::CatalogImpact).to receive(:read_only?).and_return(true)
    end

    it "refuses an unverified catalog" do
      stub_const("OwaspLlmTag::VERIFIED_CATALOGS", {})
      expect { task.execute }.to raise_error(SystemExit, /Unverified/)
    end

    it "reports local identifiers only and exits nonzero for affected plans" do
      companies = create_list(:company, 2)
      lost = create(:probe, category: "garak", name: "not-in-catalog")
      plans = companies.map do |company|
        ActsAsTenant.with_tenant(company) do
          create(:scan, company: company, probes: [ lost ], targets: [ create(:target, company: company) ])
        end
      end
      messages = []
      allow($stdout).to receive(:puts) { |line| messages << JSON.parse(line) }
      expect { task.execute }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      plans.each do |plan|
        company = messages.find { |entry| entry.fetch("company_id") == plan.company_id }
        expect(company.fetch("affected").pluck("scan_id")).to eq([ plan.id ])
      end
      expect(messages.to_json).not_to include(lost.name)
    end

    it "succeeds when there are no affected plans" do
      create(:company)
      expect { task.execute }.to output(/"affected":\[\]/).to_stdout
    end
  end
end
