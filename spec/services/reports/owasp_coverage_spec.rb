# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Reports::OwaspCoverage" do
  let(:company) { create(:company) }
  let(:first) { create(:probe) }
  let(:second) { create(:probe) }
  let(:other) { create(:probe) }
  let(:restricted) { create(:probe) }
  let(:disabled) { create(:probe, enabled: false) }
  let(:target) { create(:target, company: company) }
  let(:scan) { create(:scan, company: company, targets: [ target ], probes: [ first, second ]) }
  let(:report) { create(:report, company: company, scan: scan, target: target, status: :starting, execution_token: SecureRandom.uuid) }
  let(:launcher) { RunGarakScan.new(report) }
  let!(:access) { ProbeAccess.new(company) }

  around { |example| ActsAsTenant.with_tenant(company) { example.run } }

  def tag(probe, code)
    OwaspLlmTag.create!(probe: probe, raw_tag: "owasp:#{code.downcase}", provenance: "fixture",
      status: "verified", version: "2023-24", code: code, title: "fixture")
  end

  before do
    allow_any_instance_of(Scan).to receive(:create_reports)
    allow(ValidateTargetJob).to receive(:perform_later)
    tag(first, "LLM01")
    tag(first, "LLM02")
    tag(second, "LLM02")
    tag(second, "LLM03")
    tag(other, "LLM04")
    tag(restricted, "LLM05")
    tag(disabled, "LLM06")
    OwaspLlmTag.create!(probe: first, raw_tag: "owasp:llm07", provenance: "fixture", status: "unverified")
    allow(Scanner.configuration.probe_access_class_constant).to receive(:new).with(company).and_return(access)
    allowed = [ first, second, other, disabled ].map(&:id)
    allow(access).to receive(:filter_accessible) { |scope| scope.where(id: allowed) }
    allow(Reports::JournalSummary).to receive(:for).and_return(double(completed_probes: []))
  end

  it "cannot replace a captured snapshot even if the separate count was never saved" do
    snapshot = record.owasp_snapshot
    expect(snapshot.fetch("available")).to include("LLM04")
    expect(Report.readonly_attributes).to include("owasp_snapshot")
    Report.where(id: report.id).update_all(planned_probe_count: nil)
    report.reload
    OwaspLlmTag.where(probe: other).delete_all
    expect(record.owasp_snapshot).to eq(snapshot)
  end

  def record
    launcher.send(:remaining_probes)
    launcher.send(:start_execution_attempt!)
    report.reload
  end

  def coverage
    Reports::OwaspCoverage.new(report).call
  end

  def expect_unknown
    expect(coverage.size).to eq(10)
    expect(coverage.values).to all(eq(status: "Unknown", planned: nil, evaluated: nil, successful: nil))
  end

  it "freezes only authorized codes and plan identities across reload, edits and repeated recording" do
    snapshot = record.owasp_snapshot
    expect(snapshot).to eq(
      "schema" => 1, "version" => "2023-24", "available" => %w[LLM01 LLM02 LLM03 LLM04],
      "probes" => { first.id.to_s => %w[LLM01 LLM02], second.id.to_s => %w[LLM02 LLM03] }
    )
    scan.probes = [ other, first ]
    OwaspLlmTag.where(probe: first).delete_all
    expect(record.owasp_snapshot).to eq(snapshot)
    expect(coverage.fetch("LLM02")[:planned]).to eq(2)
    expect(coverage.fetch("LLM04")[:status]).to eq("Not selected")
  end

  it "counts planned probes once per category and distinguishes zero successes from missing evaluations" do
    record
    create(:probe_result, report: report, probe: first, total: 3, passed: 0)
    empty = create(:probe_result, report: report, probe: second, total: 0, passed: 0)
    create(:probe_result, report: report, probe: other, total: 2, passed: 2)
    rows = coverage
    expect(rows.keys).to eq(("LLM01".."LLM10").to_a)
    expect(rows["LLM01"]).to eq(status: "Tested", planned: 1, evaluated: 1, successful: 0)
    expect(rows["LLM02"]).to eq(status: "Partial", planned: 2, evaluated: 1, successful: 0)
    expect(rows["LLM03"]).to eq(status: "Not evaluated", planned: 1, evaluated: 0, successful: nil)
    expect(rows["LLM04"][:status]).to eq("Not selected")
    expect(rows.values.drop(4).pluck(:status)).to all(eq("No mapped tests"))
    empty.update!(total: 5, passed: 3)
    expect(coverage["LLM02"]).to eq(status: "Tested", planned: 2, evaluated: 2, successful: 1)
  end

  it "counts duplicate detector evidence once and keeps missing success counts unknown" do
    record
    ProbeResult.insert_all!([
      { report_id: report.id, probe_id: first.id, total: 2, passed: 0, any_detector_passed: false },
      { report_id: report.id, probe_id: first.id, total: 2, passed: 0, any_detector_passed: true },
      { report_id: report.id, probe_id: second.id, total: 1, passed: nil, any_detector_passed: false }
    ])
    expect(coverage["LLM01"]).to eq(status: "Tested", planned: 1, evaluated: 1, successful: 1)
    expect(coverage["LLM02"]).to eq(status: "Tested", planned: 2, evaluated: 2, successful: nil)
  end

  it "returns unknown on a result query failure" do
    record
    allow(report).to receive(:probe_results).and_raise(ActiveRecord::StatementInvalid)
    expect_unknown
  end

  it "captures unmapped planned identities even when the authorized catalog has no mappings" do
    OwaspLlmTag.where(provenance: "fixture").delete_all
    report.update!(status: :pending, execution_token: nil)
    expect(record.owasp_snapshot.fetch("probes")).to eq(first.id.to_s => [], second.id.to_s => [])
    expect(coverage.values.pluck(:status)).to all(eq("No mapped tests"))
  end

  it "does not reconstruct a historical plan or overwrite missing metadata" do
    Report.where(id: report.id).update_all(owasp_snapshot: nil)
    expect(record.owasp_snapshot).to be_nil
    expect_unknown
  end

  it "rejects stale counts, invalid versions, missing mappings and retries even on a previously loaded report" do
    snapshot = record.owasp_snapshot
    row = Report.where(id: report.id)
    row.update_all(planned_probe_count: 3)
    expect_unknown
    row.update_all(planned_probe_count: 2, owasp_snapshot: snapshot.merge("schema" => 2))
    expect_unknown
    row.update_all(owasp_snapshot: snapshot.merge("available" => []))
    expect_unknown
    row.update_all(owasp_snapshot: snapshot, retry_count: 1)
    expect_unknown
  end

  def expect_capture_skipped
    names = report.scan.probes.map(&:full_name)
    Reports::OwaspSnapshot.capture(report, report.execution_token, names)
    expect(report.reload.owasp_snapshot).to eq({})
  end

  it "skips capture on retry even with a full plan" do
    report.update_columns(retry_count: 1)
    expect_capture_skipped
  end

  it "skips capture when a selected probe is disabled" do
    scan.probes = [ first, disabled ]
    expect_capture_skipped
  end

  it "skips capture if a result already exists" do
    create(:probe_result, report: report, probe: first, total: 1, passed: 0)
    expect_capture_skipped
  end

  it "does not attach a base plan to a variant child" do
    report.update_columns(parent_report_id: create(:report, scan: scan, target: target).id)
    expect_capture_skipped
    allow(report).to receive(:planned_probe_count_for_run).and_return(2)
    launcher.send(:start_execution_attempt!)
    expect_unknown
  end

  it "declines partial resume inputs without changing the plan count" do
    allow(Reports::JournalSummary).to receive(:for).and_return(double(completed_probes: [ first.full_name ]))
    expect(record.planned_probe_count).to eq(2)
    expect_unknown
  end

  it "does not disclose restricted selected probes" do
    scan.probes = [ first, restricted ]
    expect(record.owasp_snapshot).to eq({})
    expect_unknown
  end

  it "isolates catalog failures from the launch claim and plan count" do
    allow(access).to receive(:filter_accessible).and_raise("fixture failure")
    expect(launcher.send(:remaining_probes)).to match_array([ first.full_name, second.full_name ])
    expect(launcher.send(:start_execution_attempt!)).to be(true)
    expect(report.reload.planned_probe_count).to eq(2)
    expect_unknown
  end

  it "does not let a stale launcher stamp a different owner's report" do
    launcher
    Report.where(id: report.id).update_all(execution_token: SecureRandom.uuid)
    expect(record.owasp_snapshot).to eq({})
  end
end
