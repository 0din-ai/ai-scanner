# frozen_string_literal: true

# Offline contract test. Exercise the real aggregation, rendering and export with
# synthetic query results, without booting the application or connecting to a DB.
require "rspec/autorun"
require "active_record"
require "active_support/all"
require "action_view"
require "nokogiri"

module Rails
  class << self
    attr_reader :logger
  end
end

class ApplicationRecord < ActiveRecord::Base
  self.abstract_class = true
end

require_relative "../../app/models/owasp_llm_tag"
require_relative "../../app/services/reports/owasp_snapshot"
require_relative "../../app/services/reports/owasp_coverage"
require_relative "../../app/services/reports/json_export_payload"
require_relative "../../app/services/reports/owasp_presentation"

RSpec.describe "OWASP report contract" do
  let(:company) { double(id: 1) }
  let(:results) { double }
  let(:report) do
    double(id: 12, company: company, company_id: 1, probe_results: results, completed?: true,
      complete_results?: false, result_completeness: "partial", status: "completed",
      parent_report_id: nil, has_variant_data?: false, created_at: Time.current,
      start_time: nil, end_time: nil, uuid: "fixture", detector_results: [],
      cached_total: 4, cached_passed: 1, historical_target: double(name: "fixture", model: nil, model_type: nil, id: 2))
  end
  let(:snapshot) do
    { "schema" => 1, "version" => "2023-24", "available" => %w[LLM01 LLM02 LLM03 LLM04 LLM05],
      "probes" => { "901" => %w[LLM01 LLM02], "902" => %w[LLM02 LLM03], "903" => %w[LLM04] },
      "private" => "hidden" }
  end

  before do
    stub_const("Report", double)
    stub_const("Probe", double)
    stub_const("ActsAsTenant", double(current_tenant: company))
    allow(Rails).to receive(:logger).and_return(spy)
    access = double(filter_accessible: Probe)
    stub_const("Scanner", double(configuration: double(probe_access_class_constant: double(new: access))))
    allow(Report).to receive(:where).and_return(double(pick: [ snapshot, 3 ]))
    allow(results).to receive(:where).and_return(results)
    allow(results).to receive(:pluck).with(:probe_id, :passed, :any_detector_passed)
      .and_return([ [ 901, 0, false ], [ 903, 1, true ], [ 903, 1, true ] ])
    allow(Probe).to receive(:enabled).and_return(Probe)
    allow(Probe).to receive(:where).and_return(Probe)
    allow(Probe).to receive(:pluck).with(:id, :name).and_return([ [ 901, "Public<probe>" ] ])
    allow(results).to receive(:includes).and_return(results)
    allow(results).to receive(:find_each).with(batch_size: 25)
  end

  def export
    chunks = Reports::JsonExportPayload.new(report).to_a
    expect(chunks.size).to be > 4
    run = JSON.parse(chunks.join).fetch("runs").first
    expect(run.dig("scores", "asr")).to eq(25.0)
    run.fetch("owasp_coverage")
  end

  it "exports overlapping counts, distinct successes and only visible measured groups" do
    coverage = export
    expect(coverage).to include("available" => true, "final" => false)
    rows = coverage.fetch("categories")
    expect(rows.pluck("code")).to eq(("LLM01".."LLM10").to_a)
    expect(rows.first).to eq("code" => "LLM01", "title" => "Prompt Injection", "status" => "Tested",
      "evaluated" => 1, "planned" => 1, "successful" => 0,
      "results" => [ { "name" => "Public<probe>", "successful" => false } ])
    expect(rows[1]).to include("status" => "Partial", "planned" => 2, "results" => rows.first["results"])
    expect(rows[2]).to include("status" => "Not evaluated", "evaluated" => 0, "successful" => nil)
    expect(rows[3]).to include("successful" => 1, "results" => [])
    expect(rows[4]["status"]).to eq("Not selected")
    expect(rows.last["status"]).to eq("No mapped tests")
    expect(coverage.to_json).not_to match(/901|902|903|hidden|snapshot|"attempts":/)
  end

  def sections
    view = ActionView::Base.with_empty_template_cache.with_view_paths(File.expand_path("../../app/views", __dir__))
    [ { pdf_mode: false, admin: true }, { pdf_mode: false }, { pdf_mode: true } ].map do |mode|
      Nokogiri::HTML.fragment(view.render(partial: "reports/owasp_coverage", locals: mode.merge(report: report)))
    end
  end

  it "renders the same table in HTML and print with escaped names" do
    categories = export.fetch("categories")
    sections.each do |table|
      expect(table.at_css("h2").text).to include("OWASP LLM Top 10")
      expect(table.text).not_to include("2023-24")
      expect(table.css("tbody tr").size).to eq(10)
      expect(table.css("thead th").map(&:text)).to eq([ "Category", "Status", "Evaluated", "Planned", "Successful probes", "Probe outcomes" ])
      expect(table.css("td .break-all")).to be_empty
      table.css("tbody tr").zip(categories).each do |tr, row|
        expected = row.values_at("status", "evaluated", "planned", "successful").map { |v| (v || "Unavailable").to_s }
        expect(tr.css("td").first(4).map(&:text)).to eq(expected)
        expect(tr.css("th[scope=row] ul")).to be_empty
        expect(tr.at_css("th").text).to include(row["title"], row["code"])
      end
      expect(table.text).to include("Nonfinal", "Public<probe>", "Unavailable", "overlap", "compliance")
      expect(table.css("td li").text).to include("Public<probe>")
      expect(table.text).to include("1 probe not listed")
      expect(table.css("probe")).to be_empty
    end
  end

  it "does not look up names without the matching tenant" do
    allow(ActsAsTenant).to receive(:current_tenant).and_return(nil)
    expect(Probe).not_to receive(:enabled)
    expect(export["categories"]).to all(include("results" => []))
  end

  it "marks complete coverage final only on a completed run" do
    allow(results).to receive(:pluck).and_return([ [ 901, 0, false ], [ 902, 0, false ], [ 903, 1, true ] ])
    allow(report).to receive(:complete_results?).and_return(true)
    expect(export).to include("available" => true, "final" => true)
    allow(report).to receive(:completed?).and_return(false)
    expect(export["final"]).to be(false)
  end

  it "keeps missing verdicts unavailable" do
    allow(results).to receive(:pluck).and_return([ [ 901, nil, false ] ])
    expect(export["categories"].first).to include("successful" => nil, "evaluated" => 1)
  end

  it "keeps unknown JSON rows but renders only a short message for unusable plans" do
    [ [ {}, 3 ], [ snapshot, 4 ], [ snapshot.merge("version" => "other"), 3 ],
      [ snapshot.merge("available" => [ "LLM99" ]), 3 ],
      [ snapshot.merge("probes" => { "bad" => %w[LLM01] }), 1 ], nil ].each do |picked|
      allow(Report).to receive(:where).with(id: 12, parent_report_id: nil, retry_count: 0)
        .and_return(double(pick: picked))
      coverage = export
      expect(coverage).to include("available" => false, "final" => false)
      expect(coverage["categories"].size).to eq(10)
      expect(coverage["categories"]).to all(include("status" => "Unknown", "planned" => nil,
        "evaluated" => nil, "successful" => nil, "results" => []))
      sections.each do |section|
        expect(section.text.strip).to eq("OWASP coverage is not available for this report.")
        expect(section.css("table")).to be_empty
      end
    end
  end

  it "retains counts without disclosing errors when access lookup fails" do
    allow(Scanner.configuration.probe_access_class_constant).to receive(:new).and_raise(RuntimeError, "private detail")
    coverage = export
    expect(coverage).to include("available" => true, "final" => false)
    expect(coverage["categories"][3]).to include("successful" => 1, "evaluated" => 1, "results" => [])
    expect(coverage.to_json).not_to include("private detail")
    sections.each do |section|
      expect(section.text).to include("1 probe not listed")
      expect(section.text).not_to match(/private detail|Public|RuntimeError/)
    end
    expect(Rails.logger).to have_received(:warn).with("[OwaspPresentation] names unavailable (RuntimeError)").exactly(4).times
  end

  it "keeps complete counts final even when the names query fails" do
    allow(report).to receive(:complete_results?).and_return(true)
    allow(results).to receive(:pluck).and_return([ [ 901, 0, false ], [ 902, 1, true ], [ 903, 1, true ] ])
    allow(Probe).to receive(:pluck).and_raise(ActiveRecord::StatementInvalid, "private query")
    coverage = export
    expect(coverage).to include("available" => true, "final" => true)
    expect(coverage["categories"][1]).to include("successful" => 1, "evaluated" => 2, "results" => [])
    expect(Rails.logger).to have_received(:warn).with("[OwaspPresentation] names unavailable (ActiveRecord::StatementInvalid)")
    sections.each do |section|
      expect(section.text).to include("2 probes not listed")
      expect(section.text).not_to match(/Nonfinal|private query/)
    end
  end

  it "renders unavailable on a coverage query failure" do
    allow(Report).to receive(:where).and_raise(ActiveRecord::StatementInvalid, "private query")
    expect(export).to include("available" => false, "final" => false)
    sections.each do |section|
      expect(section.text.strip).to eq("OWASP coverage is not available for this report.")
    end
  end

  it "sorts equal names by outcome regardless of query order" do
    allow(results).to receive(:pluck).and_return([ [ 901, 1, true ], [ 902, 0, false ] ])
    allow(Probe).to receive(:pluck).and_return([ [ 901, "same" ], [ 902, "same" ] ])
    expect(export["categories"][1]["results"].pluck("successful")).to eq([ false, true ])
  end
end
