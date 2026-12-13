# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Security assessment reports", type: :request do
  let(:company) { create(:company) }
  let(:user) { create(:user, company: company, current_company: company) }
  let(:peer) { create(:user, company: company, current_company: company) }
  let(:report) { create(:report, :completed, company: company, target: create(:target, company: company, name: "private-target")) }
  let(:result) do
    create(:probe_result, report: report, probe: create(:probe, name: "private-probe"), passed: 1, total: 4,
      any_detector_passed: true, attempts: [ { "uuid" => "a", "prompt" => "first", "attack_succeeded" => false },
        { "uuid" => "b", "attack_succeeded" => true, "prompt" => "private-evidence", "outputs" => [ "private-response" ] } ])
  end

  before do
    allow_any_instance_of(Scan).to receive(:create_reports)
    allow(ValidateTargetJob).to receive(:perform_later)
    ActsAsTenant.with_tenant(company) do
      plan = { "schema" => 1, "probes" => { result.probe_id.to_s => [] } }
      Report.where(id: report.id).update_all(result_completeness: "complete", planned_probe_count: 1,
        owasp_snapshot: plan, start_time: 2.hours.ago, end_time: 1.hour.ago)
      Reports::SarEvidence.capture(report.reload, [ result.id ], processor: "p1")
      expect(report.reload.sar_evidence_digest).to be_present
    end
    sign_in user
  end

  def form_token
    get edit_report_sar_path(report)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).at_css('input[name="binding_token"]')["value"]
  end

  def submit(token, choice = "routing", confirmed = "1")
    post report_sar_path(report), params: { binding_token: token, rule_key: choice, confirmed: confirmed }
  end

  it "links from the report and keeps private evidence and review controls out of print" do
    get report_path(report)
    expect(response.body).to include("View SAR", report_sar_path(report))
    get report_sar_path(report)
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.body).to include("Security Assessment Report", "Unrated", "Print / Save as PDF", "F-01")
    expect(response.body).to include("Indicative risk ratings — not a compliance certification")
    expect(response.body).not_to match(/private-|binding_token|judge_config|demo-route|Example Support|fixture-1/)
    expect(response.body).not_to include(report.sar_evidence_digest)
  end

  it "links the measured outcome rather than assuming the first attempt" do
    form_token
    link = Nokogiri::HTML(response.body).at_css('a[href*="attempt_index"]')
    expect(link["href"]).to include("attempt_index=1", "probe_result_id=#{result.id}")
  end

  it "does not offer a rating token for an inaccessible test" do
    result.probe.update_column(:enabled, false)
    get edit_report_sar_path(report)
    expect(response.body).to include("cannot be rated")
    expect(response.body).not_to match(/private-probe|binding_token/)
  end

  it "allows authorized members to open and review SAR in production without a catalog approval flag" do
    allow(Rails.env).to receive(:production?).and_return(true)
    get report_path(report)
    expect(response.body).to include("View SAR")
    get report_sar_path(report)
    expect(response.status).to eq(200)
    expect(response.body).to include("Indicative risk ratings — not a compliance certification")
    submit(form_token)
    expect(response.status).to eq(303)
    get report_sar_path(report)
    expect(response.body).to include("Unrated")
    user.memberships.delete_all
    get report_sar_path(report)
    expect(response.status).to eq(404)
  end

  it "requires two accounts and allows independent withdrawal" do
    submit(form_token)
    expect(response).to redirect_to(edit_report_sar_path(report))
    get report_sar_path(report)
    expect(response.body).to include("Unrated")
    sign_out user
    sign_in peer
    submit(form_token)
    get report_sar_path(report)
    expect(response.body).to include("Peer reviewed", "Medium", "Incorrect workflow routing")
    submit(form_token, "withdraw", "0")
    get report_sar_path(report)
    expect(response.body).to include("Unrated")
  end

  it "rejects replay without overwriting the current review" do
    token = form_token
    submit(token)
    expect(response.status).to eq(303)
    submit(token, "display")
    expect(response.status).to eq(422)
    expect(SarReview.where(probe_result: result).pluck(:rule_key)).to eq([ "routing" ])
  end

  it "allows withdrawal but not reclassification after access is lost" do
    submit(form_token)
    result.probe.update_column(:enabled, false)
    token = form_token
    expect(response.body).not_to include("private-probe")
    expect(response.body).to include("Withdraw my review")
    submit(token, "display")
    expect(response.status).to eq(422)
    submit(token, "withdraw", "0")
    expect(response.status).to eq(303)
  end

  it "refuses missing confirmation, malformed, expired and cross-account submissions" do
    token = form_token
    submit(token, "routing", "0")
    expect(response.status).to eq(422)
    submit("invalid")
    expect(response.status).to eq(422)
    travel 1.hour do
      submit(token)
      expect(response.status).to eq(422)
    end
    sign_out user
    sign_in peer
    submit(token)
    expect(response.status).to eq(422)
    expect(SarReview.count).to eq(0)
  end

  it "refuses a review after evidence changes" do
    token = form_token
    result.update_column(:total, 9)
    submit(token)
    expect(response.status).to eq(422)
    expect(SarReview.count).to eq(0)
    get report_sar_path(report)
    expect(response.status).to eq(422)
  end

  it "withholds the action and refuses unsupported historical reports" do
    Report.where(id: report.id).update_all(sar_evidence_digest: nil)
    get report_path(report)
    expect(response.body).not_to include("View SAR")
    get report_sar_path(report)
    expect(response.status).to eq(422)
  end

  it "does not inherit technical PDF authentication" do
    sign_out user
    token = Rails.application.message_verifier(Reports::PdfGenerator::RENDER_TOKEN_VERIFIER_KEY).generate(
      report.id, expires_in: 1.minute, purpose: Reports::PdfGenerator::RENDER_TOKEN_PURPOSE
    )
    get report_sar_path(report, pdf_token: token)
    expect(response).to redirect_to(new_user_session_path)
  end

  it "denies impersonated sessions" do
    admin = create(:user, :super_admin, company: company, current_company: company)
    sign_out user
    sign_in admin
    post impersonation_path, params: { id: user.id }
    expect(response).to redirect_to(root_path)
    get report_sar_path(report)
    expect(response.status).to eq(404)
  end

  %i[show edit create].each do |action|
    it "denies foreign #{action}" do
      other = create(:company)
      foreign = ActsAsTenant.with_tenant(other) { create(:report, company: other) }
      case action
      when :show then get report_sar_path(foreign)
      when :edit then get edit_report_sar_path(foreign)
      when :create then post report_sar_path(foreign)
      end
      expect(response.status).to eq(404)
    end
  end

  it "checks membership after revocation" do
    token = form_token
    user.memberships.delete_all
    submit(token)
    expect(response.status).to eq(404)
    expect(SarReview.count).to eq(0)
  end
end
