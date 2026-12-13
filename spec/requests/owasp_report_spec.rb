# frozen_string_literal: true

require "rails_helper"

RSpec.describe "OWASP report presentation", type: :request do
  let(:company) { create(:company) }
  let(:user) { create(:user, :super_admin, company: company) }
  let(:probe) { create(:probe, name: "Visible fixture", category: "garak") }
  let(:restricted) { create(:probe, name: "Restricted fixture", category: "garak", enabled: false) }
  let(:report) { create(:report, :completed, company: company, target: create(:target, company: company)) }

  before do
    user.update!(current_company: company)
    sign_in user
    ActsAsTenant.current_tenant = company
    snapshot = { schema: 1, version: "2023-24", available: %w[LLM01 LLM02],
      probes: { probe.id.to_s => %w[LLM01 LLM02], restricted.id.to_s => %w[LLM02] }, private: "snapshot-marker" }
    Report.where(id: report.id).update_all(owasp_snapshot: snapshot, planned_probe_count: 2, result_completeness: "partial")
    create(:probe_result, report: report, probe: probe, passed: 0, total: 2,
      attempts: [ { "prompt" => "prompt-marker", "outputs" => [ "response-marker" ] } ])
    create(:probe_result, report: report, probe: restricted, passed: 1, total: 1)
    report.reload
  end

  def exported_coverage(run = report)
    get json_export_report_path(run)
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("snapshot-marker")
    JSON.parse(response.body).fetch("runs").first.fetch("owasp_coverage")
  end

  def report_pages(run = report)
    [ report_path(run), report_detail_path(run), report_detail_path(run, pdf: true) ]
  end

  def each_section(run = report)
    report_pages(run).each do |path|
      get path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("snapshot-marker")
      section = Nokogiri::HTML(response.body).at_css("[data-owasp-coverage]")
      expect(section).to be_present
      yield section
    end
  end

  def expect_unavailable(run)
    coverage = exported_coverage(run)
    expect(coverage).to include("available" => false, "final" => false)
    expect(coverage["categories"].size).to eq(10)
    expect(coverage["categories"]).to all(include("status" => "Unknown", "planned" => nil,
      "evaluated" => nil, "successful" => nil, "results" => []))
    each_section(run) do |section|
      expect(section.text.strip).to eq("OWASP coverage is not available for this report.")
      expect(section.css("table")).to be_empty
    end
  end

  it "agrees across the admin overview, customer HTML, PDF mode and streamed export" do
    coverage = exported_coverage
    expect(coverage.to_json).not_to match(/Restricted fixture|marker|probe_id|owasp_snapshot/)
    expect(coverage).to include("available" => true, "final" => false)
    expect(coverage["categories"].second).to include("successful" => 1, "evaluated" => 2)
    each_section do |section|
      expect(section.text).to include("1 probe not listed")
      expect(section.css("th li")).to be_empty
      expect(section.text).to include("OWASP LLM Top 10", "Visible fixture", "Nonfinal")
      expect(section.text).not_to include("2023-24")
      expect(section.to_html).not_to match(/Restricted fixture|marker|owasp_snapshot/)
      rows = section.css("tbody tr")
      expect(rows.size).to eq(10)
      coverage["categories"].zip(rows).each do |category, row|
        cells = row.css("td").map { |cell| cell.text.strip }
        expect(row.at_css("th").text).to include(category["code"], category["title"])
        expect(cells.first(4)).to eq(category.values_at("status", "evaluated", "planned", "successful").map { |v| (v || "Unavailable").to_s })
      end
    end
  end

  it "shows unavailable for a legacy report" do
    Report.where(id: report.id).update_all(owasp_snapshot: {})
    expect_unavailable(report)
  end

  it "does not trust the initial snapshot after a retry" do
    report.update_columns(retry_count: 1, result_completeness: "complete")
    expect_unavailable(report)
  end

  it "shows unavailable when opening a variant directly even with a matching plan" do
    child = create(:report, :completed, company: company, target: report.target, parent_report: report)
    Report.where(id: child.id).update_all(owasp_snapshot: report.owasp_snapshot, planned_probe_count: 2)
    expect_unavailable(child)
  end

  %w[running failed stopped].each do |status|
    it "keeps measured coverage nonfinal when #{status}" do
      report.update_columns(status: status, result_completeness: "complete")
      expect(exported_coverage).to include("available" => true, "final" => false)
      each_section { |section| expect(section.at_css("h2").text).to include("Nonfinal") }
    end
  end

  it "keeps counts when the optional access lookup fails" do
    access = Scanner.configuration.probe_access_class_constant
    allow(access).to receive(:new).and_raise(RuntimeError, "lookup-detail")
    coverage = exported_coverage
    expect(coverage["categories"].second).to include("successful" => 1, "evaluated" => 2, "results" => [])
    expect(response.body).not_to include("lookup-detail")
    each_section do |section|
      expect(section.text).to include("2 probes not listed")
      expect(section.text).not_to include("Visible fixture")
      expect(response.body).not_to include("lookup-detail")
    end
  end

  context "as a normal company member" do
    let(:user) { create(:user, company: company) }

    it "shows final coverage with escaped names for a complete report" do
      probe.update_column(:name, "Visible <fixture>")
      report.update_column(:result_completeness, "complete")
      expect(exported_coverage).to include("available" => true, "final" => true)
      each_section do |section|
        expect(section.at_css("h2").text).not_to include("Nonfinal")
        expect(section.css("td li").text).to include("Visible <fixture>")
        expect(section.css("fixture")).to be_empty
      end
    end
  end

  [ false, true ].each do |admin|
    context "with super_admin=#{admin} in a different active company" do
      let(:user) { create(:user, company: company, super_admin: admin) }

      {
        overview: ->(run) { report_path(run) },
        detail: ->(run) { report_detail_path(run) },
        pdf: ->(run) { report_detail_path(run, pdf: true) },
        export: ->(run) { json_export_report_path(run) }
      }.each do |surface, route|
        it "returns 404 for the foreign #{surface} with an authenticated session" do
          other = create(:company)
          foreign = ActsAsTenant.with_tenant(other) { create(:report, :completed, company: other) }
          get instance_exec(foreign, &route)
          expect(response).to have_http_status(:not_found)
        end
      end
    end
  end

  it "uses the report tenant in a signed PDF render without a session" do
    token = Rails.application.message_verifier(Reports::PdfGenerator::RENDER_TOKEN_VERIFIER_KEY).generate(
      report.id, expires_in: Reports::PdfGenerator::RENDER_TOKEN_TTL, purpose: Reports::PdfGenerator::RENDER_TOKEN_PURPOSE
    )
    sign_out user
    ActsAsTenant.current_tenant = nil
    get report_detail_path(report, pdf: true, pdf_token: token)
    expect(response).to have_http_status(:ok)
    section = Nokogiri::HTML(response.body).at_css("[data-owasp-coverage]")
    expect(section.text).to include("Visible fixture")
    expect(section.text).not_to include("Restricted fixture")
  end

  it "keeps the snapshot out of generic and nested serialization" do
    expect(report.inspect).not_to include("snapshot-marker")
    expect(report.serializable_hash).not_to have_key("owasp_snapshot")
    expect(report.as_json(only: [ :owasp_snapshot ])).to eq({})
    expect(report.scan.to_json(include: :reports)).not_to include("snapshot-marker")
  end

  it "does not reuse primary coverage for the child" do
    child = create(:report, :completed, company: company, target: report.target, parent_report: report)
    runs = JSON.parse(Reports::JsonExportPayload.new(report.reload).to_a.join).fetch("runs")
    expect(runs.pluck("role")).to eq(%w[primary variant])
    expect(runs.last.dig("report", "id")).to eq(child.id)
    expect(runs.last.dig("owasp_coverage", "categories")).to all(include("status" => "Unknown", "planned" => nil))
  end

  it "does not present a loaded foreign report in another tenant" do
    foreign = report
    ActsAsTenant.with_tenant(create(:company)) do
      categories = Reports::OwaspPresentation.new(foreign).call.fetch(:categories)
      expect(categories).to all(include(status: "Unknown", results: [], evaluated: nil))
    end
  end
end
