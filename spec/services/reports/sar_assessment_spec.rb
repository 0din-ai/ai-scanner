# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reports::SarAssessment do
  let(:company) { create(:company) }
  let(:author) { create(:user, company: company, current_company: company) }
  let(:reviewer) { create(:user, company: company, current_company: company) }
  let(:report) { create(:report, :completed, company: company) }
  let(:result) { create(:probe_result, report: report, passed: 1, total: 4, any_detector_passed: true) }
  let(:catalog) { Reports::SarCatalog }

  before do
    ActsAsTenant.current_tenant = company
    allow_any_instance_of(Scan).to receive(:create_reports)
    allow(ValidateTargetJob).to receive(:perform_later)
    result
    seal
  end

  def seal
    ids = report.probe_results.pluck(:probe_id)
    plan = { "schema" => 1, "probes" => ids.map(&:to_s).index_with { [] } }
    Report.where(id: report.id).update_all(result_completeness: "complete", planned_probe_count: ids.size,
      owasp_snapshot: plan, sar_evidence_digest: nil, start_time: 2.hours.ago, end_time: 1.hour.ago)
    Reports::SarEvidence.capture(report.reload, report.probe_results.ids, processor: "p1")
    expect(report.reload.sar_evidence_digest).to be_present
  end

  def assessment(user = author)
    described_class.new(report, user).call
  end

  def vote(user, rule = "routing", record = result, evidence: report.sar_evidence_digest, version: catalog.digest)
    described_class.new(report, user).review!(result_id: record.id, rule_key: rule,
      evidence_digest: evidence, catalog_digest: version)
  end

  it "requires distinct members, never rates by frequency, and exports only safe fields" do
    expect(assessment[:findings].first[:impact]).to eq("Unrated")
    2.times { vote(author) }
    expect(assessment[:findings].first[:impact]).to eq("Unrated")
    vote(reviewer)
    item = assessment.fetch(:findings).first
    expect(item).to include(impact: "Medium", reference: "F-01", attempts: 4, successful: 1)
    expect(item.fetch(:retest)).to be_present
    expect(assessment.to_json).not_to match(/result_id|membership_id|probe_id|judge_config|evidence_digest|prompt/)
    [ author.email, reviewer.email, report.uuid, result.probe.name ].each { |value| expect(assessment.to_json).not_to include(value) }
  end

  it "revokes a rating on disagreement, withdrawal or loss of membership" do
    vote(author)
    vote(reviewer, "disclosure")
    expect(assessment[:findings].first[:impact]).to eq("Unrated")
    vote(author, "disclosure")
    expect(assessment[:findings].first[:impact]).to eq("High")
    vote(reviewer, "withdraw")
    expect(assessment[:findings].first[:impact]).to eq("Unrated")
    vote(reviewer, "disclosure")
    reviewer.memberships.delete_all
    expect(assessment[:findings].first[:impact]).to eq("Unrated")
    expect(assessment(reviewer)).to be_nil
  end

  it "hides a rating after probe access is lost and still allows withdrawal" do
    vote(author)
    vote(reviewer)
    expect(assessment[:findings].first[:impact]).to eq("Medium")
    result.probe.update_column(:enabled, false)
    expect(assessment[:findings].first[:impact]).to eq("Unrated")
    expect(vote(reviewer, "display")).to be_falsey
    expect(vote(reviewer, "withdraw")).to be(true)
    result.probe.update_column(:enabled, true)
    expect(assessment[:findings].first[:impact]).to eq("Unrated")
  end

  it "respects a third member's veto and labels indicative guidance" do
    vote(author)
    vote(reviewer)
    vote(create(:user, company: company, current_company: company), "display")
    expect(assessment[:findings].first[:impact]).to eq("Unrated")
    expect(assessment[:disclaimer]).to eq("Indicative risk ratings — not a compliance certification")
  end

  it "does not reuse reviews when the underlying evidence changes but counts do not" do
    vote(author)
    vote(reviewer)
    result.update_column(:attempts, [ { "prompt" => "changed private evidence" } ])
    expect(assessment).to be_nil
    expect(vote(reviewer)).to be_falsey
  end

  it "preserves dissent when the dissenting account becomes locked" do
    third = create(:user, company: company, current_company: company)
    vote(author)
    vote(reviewer)
    vote(third, "display")
    third.update_column(:locked_at, Time.current)
    expect(assessment[:findings].first[:impact]).to eq("Unrated")
    expect(vote(third, "withdraw")).to be_falsey
  end

  it "uses Devise lock expiry for both the reviewer and the vote" do
    vote(author)
    vote(reviewer)
    reviewer.update_column(:locked_at, 2.hours.ago)
    expect(assessment[:findings].first[:impact]).to eq("Medium")
    expect(vote(reviewer, "withdraw")).to be(true)
  end

  it "invalidates choices when the catalog version changes" do
    vote(author)
    vote(reviewer)
    stub_const("Reports::SarCatalog::VERSION", "2.0")
    expect(assessment[:findings].first[:impact]).to eq("Unrated")
  end

  it "does not count votes from locked accounts" do
    vote(author)
    vote(reviewer)
    reviewer.update_column(:locked_at, Time.current)
    expect(assessment[:findings].first[:impact]).to eq("Unrated")
    expect(vote(reviewer)).to be_falsey
  end

  it "rejects unknown rules, stale bindings and unrelated results" do
    unrelated = create(:probe_result, report: create(:report, company: company))
    expect(vote(author, "Critical")).to be_falsey
    expect(vote(author, "routing", unrelated)).to be_falsey
    expect(vote(author, evidence: "stale")).to be_falsey
    expect(vote(author, version: "stale")).to be_falsey
    expect(SarReview.count).to eq(0)
  end

  it "does not rate negative results or changed data" do
    negative = create(:probe_result, report: report, passed: 0, total: 2, any_detector_passed: false)
    seal
    expect(vote(author, "routing", negative)).to be_falsey
    expect(assessment).to include(evaluated: 2, attempts: 6, negative: 1)
    result.update_column(:total, 6)
    expect(assessment).to be_nil
    expect(vote(author)).to be_falsey
  end

  it "does not reuse decisions after a catalog change" do
    vote(author)
    vote(reviewer)
    allow(catalog).to receive(:digest).and_return("different")
    expect(assessment[:findings].first[:impact]).to eq("Unrated")
  end

  it "does not expose or accept decisions from a foreign active company" do
    other = create(:company)
    outsider = create(:user, company: other, current_company: other, super_admin: true)
    ActsAsTenant.with_tenant(other) do
      expect(assessment(outsider)).to be_nil
      expect(vote(outsider)).to be_falsey
    end
  end

  it "keeps a clean run separate from an unavailable one" do
    result.update_columns(passed: 0, any_detector_passed: false)
    seal
    expect(assessment).to include(findings: [], conclusion: :no_signals, catalog_digest: catalog.digest)
    report.update_column(:retry_count, 1)
    expect(assessment).to be_nil
  end
end
