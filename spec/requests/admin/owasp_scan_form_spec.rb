# frozen_string_literal: true

require "rails_helper"

RSpec.describe "OWASP scan form", type: :request do
  let(:company) { create(:company) }
  let(:user) { create(:user, company: company, super_admin: false) }
  let(:target) { create(:target, company: company) }
  let(:detector) { create(:detector, name: "fixture.Group") }
  let(:shared) { create(:probe, detector: detector, category: "garak") }
  let(:other) { create(:probe, detector: detector, category: "garak") }
  let(:restricted) { create(:probe, detector: detector, category: "garak") }
  let(:disabled) { create(:probe, :disabled, detector: detector, category: "garak") }

  before do
    allow_any_instance_of(Scan).to receive(:create_reports)
    allow(ValidateTargetJob).to receive(:perform_later)
    user.update!(current_company: company)
    sign_in user
    ActsAsTenant.current_tenant = company

    [ [ shared, "LLM01" ], [ shared, "LLM02" ], [ restricted, "LLM03" ], [ disabled, "LLM04" ] ].each do |probe, code|
      OwaspLlmTag.create!(probe: probe, raw_tag: "owasp:#{code.downcase}", provenance: "fixture",
        status: "verified", version: "2023-24", code: code, title: "fixture")
    end
    # Simulate a tier restriction while leaving policy resolution and enabled filtering intact.
    access = ProbeAccess.new(company)
    allow(Scanner.configuration.probe_access_class_constant).to receive(:new).with(company).and_return(access)
    allowed = [ shared.id, other.id, disabled.id ]
    allow(access).to receive(:filter_accessible) { |scope| scope.where(id: allowed) }
  end

  def fields(path)
    get path
    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    inputs = doc.css('input[name="scan[probe_ids][]"]')
    mirrors = doc.css('#probes_owasp input[data-probe-id]')
    expect(doc.css('#probes_owasp input[name]')).to be_empty
    expect(doc.css('#probes_owasp input[data-group-toggle]').size).to eq(3)
    expect(inputs.map { |input| input["value"] }).to match_array([ shared.id.to_s, other.id.to_s ])
    expect(mirrors.map { |input| input["name"] }.compact).to be_empty
    ids = mirrors.map { |input| input["data-probe-id"] }
    expect(ids).to match_array([ shared.id.to_s, shared.id.to_s, other.id.to_s ])
    inputs.select { |input| input.key?("checked") }.map { |input| input["value"] }
  end

  it "limits both new and edit checklists even when inaccessible probes were previously saved" do
    scan = create(:scan, company: company, targets: [ target ], probes: [ shared, restricted, disabled ])
    fields(new_scan_path)
    expect(fields(edit_scan_path(scan))).to eq([ shared.id.to_s ])
  end

  it "persists edited IDs once and copies the checked fields through create without launching reports" do
    scan = create(:scan, company: company, targets: [ target ], probes: [ other ])
    patch scan_path(scan), params: { scan: { probe_ids: [ shared.id ] } }
    expect(response).to redirect_to(scan_path(scan))
    expect(scan.reload.probe_ids).to eq([ shared.id ])
    ids = fields(edit_scan_path(scan))
    expect(ids).to eq([ shared.id.to_s ])

    post scans_path, params: { scan: { name: "Fixture copy", target_ids: [ target.id ], probe_ids: ids } }
    copy = Scan.find_by!(name: "Fixture copy")
    expect(response).to redirect_to(scan_path(copy))
    expect(copy.id).not_to eq(scan.id)
    expect(copy.probe_ids).to eq([ shared.id ])
    expect(fields(edit_scan_path(copy))).to eq(ids)
    expect(Report.where(scan: [ scan, copy ])).to be_empty
  end
end
