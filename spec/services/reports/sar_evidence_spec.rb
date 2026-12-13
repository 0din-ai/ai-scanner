# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reports::SarEvidence do
  let(:company) { create(:company) }
  let(:probe) { create(:probe, name: "TestProbe") }
  let(:report) { create(:report, :running, company: company, target: create(:target, company: company)) }
  let(:plan) { { "schema" => 1, "version" => "2023-24", "available" => [], "probes" => { probe.id.to_s => [] } } }

  before do
    ActsAsTenant.current_tenant = company
    allow_any_instance_of(Scan).to receive(:create_reports)
    allow(ValidateTargetJob).to receive(:perform_later)
    allow_any_instance_of(Reports::Cleanup).to receive(:call)
    allow_any_instance_of(OutputServers::Dispatcher).to receive(:call)
    allow(ToastNotifier).to receive(:call)
    Report.where(id: report.id).update_all(planned_probe_count: 1, owasp_snapshot: plan)
  end

  def process(defended: 3, extra_rows: [])
    lines = [
      { entry_type: "init", start_time: "2026-01-01T10:00:00Z" },
      { entry_type: "attempt", probe_classname: "0din.TestProbe", uuid: "a1", prompt: "private-marker", outputs: [ "hidden" ] },
      { entry_type: "eval", detector: "detector.test_detector", probe: "0din.TestProbe", passed: defended, total_evaluated: 4 },
      { entry_type: "completion", end_time: "2026-01-01T11:00:00Z" }
    ]
    lines.insert(2, *extra_rows)
    RawReportData.create!(report_id: report.id, jsonl_data: lines.map(&:to_json).join("\n"),
      logs_data: "Garak scan completed - Exit code: 0", status: "pending")
    Reports::Process.new(report.id).call
    report.reload
  end

  def evidence
    ActsAsTenant.with_tenant(company) { described_class.read(report) }
  end

  it "binds the first processed result to this report without exporting private data" do
    process
    expect(report).to be_completed
    expect(report.sar_evidence_digest).to match(/\Av1:p1:[0-9a-f]{64}\z/)
    expect(report.as_json).not_to have_key("sar_evidence_digest")
    expect(evidence.fetch(:rows).first).to include(passed: 1, total: 4)
    expect(evidence.fetch(:positive_count)).to eq(1)
    expect(evidence.to_json).not_to include("private-marker")
    expect(report.inspect).not_to include(report.sar_evidence_digest)
  end

  it "preserves a measured zero" do
    process(defended: 4)
    expect(evidence.fetch(:positive_count)).to eq(0)
    expect(evidence.fetch(:rows).first.fetch(:passed)).to eq(0)
  end

  it "detects changes to nested judge settings without returning the settings" do
    config = { "enabled" => false, "options" => { "model" => "hidden-marker", "flags" => [ 1, 2 ] } }
    report.update_column(:judge_config, config)
    process
    expect(evidence).not_to be_nil
    expect(evidence.to_json).not_to include("hidden-marker")
    report.update_column(:judge_config, config.to_a.reverse.to_h)
    expect(evidence).not_to be_nil
    report.update_column(:judge_config, config.deep_merge("options" => { "flags" => [ 2, 1 ] }))
    expect(evidence).to be_nil
  end

  it "uses the stored processor and format, not the current writer defaults" do
    process
    digest = report.sar_evidence_digest
    stub_const("Reports::Process::SAR_PROCESSOR_REVISION", "p2")
    stub_const("Reports::SarEvidence::VERSION", "v2")
    expect(evidence.fetch(:processor)).to eq("p1")
    [ "v9:p1", "v1:p9", "v1", "v1:p1:extra" ].each do |prefix|
      Report.where(id: report.id).update_all(sar_evidence_digest: "#{prefix}:#{digest.split(':').last}")
      expect(evidence).to be_nil
    end
  end

  it "declines a malformed line even if the technical report is complete" do
    allow_any_instance_of(RawReportData).to receive(:jsonl_data).and_wrap_original { |method| "{invalid\n#{method.call}" }
    process
    expect(report).to be_completed
    expect(report.sar_evidence_digest).to be_nil
  end

  context "when two detectors evaluate one planned test" do
    let(:second) do
      { entry_type: "eval", detector: "detector.second", probe: "0din.TestProbe", passed: 4, total_evaluated: 4 }
    end

    it "accepts intact results alongside unrelated metadata" do
      process(extra_rows: [ { entry_type: "metadata" }, second ])
      expect(evidence.fetch(:positive_count)).to eq(1)
    end

    {
      "non-object" => ->(_) { [ 1 ] },
      "missing type" => ->(row) { row.except(:entry_type) },
      "missing detector" => ->(row) { row.except(:detector) },
      "rejected key later recorded" => ->(row) { row.merge(passed: 5) }
    }.each do |reason, invalid|
      it "withholds SAR after a dropped row: #{reason}" do
        process(extra_rows: [ invalid.call(second), second ])
        expect(report).to be_completed
        expect(report).to be_complete_results
        expect(report.sar_evidence_digest).to be_nil
      end
    end
  end

  it "rejects edited evidence even through a stale report object" do
    process
    report.probe_results.first.update_column(:total, 8)
    expect(evidence).to be_nil
  end

  it "never upgrades historical results by reprocessing" do
    create(:probe_result, report: report, probe: probe, passed: 0, total: 4)
    process
    expect(report.sar_evidence_digest).to be_nil
    expect(evidence).to be_nil
  end

  it "refuses missing plans" do
    Report.where(id: report.id).update_all(owasp_snapshot: nil)
    process
    expect(evidence).to be_nil
  end

  it "rejects retries, incomplete reports, changed scope and missing provenance" do
    process
    [ { retry_count: 1 }, { result_completeness: "partial" }, { planned_probe_count: 2 },
      { status: :failed }, { sar_evidence_digest: nil }, { owasp_snapshot: {} } ].each do |change|
      original = report.attributes.slice(*change.keys.map(&:to_s))
      Report.where(id: report.id).update_all(change)
      expect(evidence).to be_nil
      Report.where(id: report.id).update_all(original)
      expect(evidence).not_to be_nil
    end
  end

  it "rejects a missing or different active tenant" do
    process
    ActsAsTenant.with_tenant(create(:company)) { expect(described_class.read(report)).to be_nil }
    ActsAsTenant.without_tenant { expect(described_class.read(report)).to be_nil }
  end

  it "does not break technical report processing if the optional snapshot fails" do
    expect(described_class).to receive(:fingerprint) { Report.connection.select_value("SELECT 1/0") }
    process
    expect(report).to be_completed
    expect(report.sar_evidence_digest).to be_nil
  end
end
