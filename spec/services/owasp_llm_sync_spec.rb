require "rails_helper"

RSpec.describe "OWASP LLM reporting metadata" do
  let(:source) { GarakCommunityProbeSource.new }
  let(:entry) { { "tags" => %w[owasp:llm09 owasp:llm10 owasp:llm09 cwe:79], "techniques" => [ "Misinformation" ] } }
  let(:catalog) { { "probes" => { "synthetic.Example" => entry } } }
  let(:probe) { Probe.find_by!(name: "synthetic.Example") }

  let(:path) { Rails.root.join(GarakCommunityProbeSource::FILE_PATH) }
  let(:requirements) { Rails.root.join("garak-requirements.txt").to_s }
  let(:provenance) { "garak==0.17.1 sha256=#{digest}" }

  def digest
    Digest::SHA256.hexdigest(catalog.to_json)
  end

  def trust_synthetic_catalog
    stub_const("OwaspLlmTag::VERIFIED_CATALOGS", { [ "garak==0.17.1", digest ] => "2023-24" })
  end

  before do
    allow(File).to receive(:read).and_call_original
    allow(File).to receive(:read).with(path) { catalog.to_json }
    allow(File).to receive(:read).with(requirements).and_return("garak==0.17.1")
    allow(source).to receive(:taxonomy_categories_map).and_return({})
    trust_synthetic_catalog
    allow(DataSyncVersion).to receive(:record_sync)
  end

  it "keeps distinct pinned garak categories separate from internal techniques" do
    source.sync(Time.current)
    expect(probe.techniques.pluck(:name)).to eq([ "Misinformation" ])
    expect(probe.owasp_llm_tags.pluck(:raw_tag, :provenance, :status, :version, :code, :title)).to match_array([
      [ "owasp:llm09", provenance, "verified", "2023-24", "LLM09", "Overreliance" ],
      [ "owasp:llm10", provenance, "verified", "2023-24", "LLM10", "Model Theft" ]
    ])
  end

  it "retains unknown OWASP tags without assigning any category" do
    entry["tags"] = [ "owasp:llm99", "owasp:llm02:2025", "cwe:79", nil ]
    trust_synthetic_catalog
    source.sync(Time.current)
    expect(probe.owasp_llm_tags.pluck(:raw_tag, :status, :version, :code, :title)).to match_array([
      [ "owasp:llm99", "unverified", nil, nil, nil ],
      [ "owasp:llm02:2025", "unverified", nil, nil, nil ]
    ])
  end

  it "does not extend the verified mapping to another dependency pin" do
    source.sync(Time.current)
    link = probe.owasp_llm_tags.first
    expect(link.status).to eq("verified")
    allow(File).to receive(:read).with(requirements).and_return("garak==9.9.9")
    source.sync_reporting!
    expect(link.reload.attributes.values_at("provenance", "status", "version", "code", "title"))
      .to eq([ "garak==9.9.9 sha256=#{digest}", "unverified", nil, nil, nil ])
  end

  it "hashes the exact JSON bytes parsed even when only whitespace changes" do
    source.sync(Time.current)
    changed = catalog.to_json + " "
    allow(File).to receive(:read).with(path).and_return(changed)
    source.sync_reporting!
    expect(probe.owasp_llm_tags.pluck(:provenance, :status, :version, :code, :title).uniq)
      .to eq([ [ "garak==0.17.1 sha256=#{Digest::SHA256.hexdigest(changed)}", "unverified", nil, nil, nil ] ])
  end

  it "normalizes only the exact garak pin and excludes unrelated requirements" do
    allow(File).to receive(:read).with(requirements).and_return(<<~PINS)
      # garak==1.2.3
      another==2
      Garak == 0.17.1  # pinned
        --hash=sha256:abc
    PINS
    source.sync(Time.current)
    expect(probe.owasp_llm_tags.pluck(:provenance, :status).uniq).to eq([ [ provenance, "verified" ] ])
  end

  it "allows a continued requirement with multiple hashes" do
    allow(File).to receive(:read).with(requirements).and_return(<<~'PINS')
      garak==0.17.1 \
        --hash=sha256:abc \
        --hash=sha256:def
    PINS
    source.sync(Time.current)
    expect(probe.owasp_llm_tags.pluck(:provenance, :status).uniq).to eq([ [ provenance, "verified" ] ])
  end

  it "fails closed for conflicting pins" do
    allow(File).to receive(:read).with(requirements).and_return("garak==0.17.1\ngarak==2")
    source.sync(Time.current)
    expect(probe.owasp_llm_tags.pluck(:status).uniq).to eq([ "unverified" ])
  end

  it "keeps the first raw spelling of case variants" do
    entry["tags"] = %w[OWASP:LLM01 owasp:llm01]
    trust_synthetic_catalog
    source.sync(Time.current)
    expect(probe.owasp_llm_tags.pluck(:raw_tag, :code)).to eq([ [ "OWASP:LLM01", "LLM01" ] ])
  end

  it "preserves link IDs on repeat sync and drops replaced or missing tags" do
    source.sync(Time.current)
    expect { source.sync(Time.current) }.not_to change { probe.owasp_llm_tags.order(:id).ids }
    entry["tags"] = [ "owasp:llm02" ]
    source.sync(Time.current)
    expect(probe.owasp_llm_tags.pluck(:raw_tag, :title)).to eq([ [ "owasp:llm02", nil ] ])
    entry.delete("tags")
    source.sync(Time.current)
    expect(probe.owasp_llm_tags).to be_empty
  end

  it "prunes disappeared community records only after a complete import" do
    source.sync(Time.current)
    catalog["probes"].clear
    catalog["errors"] = [ "synthetic partial export" ]
    source.sync(Time.current)
    expect(probe.owasp_llm_tags.count).to eq(2)
    catalog.delete("errors")
    source.sync(Time.current)
    expect(probe.owasp_llm_tags).to be_empty
  end

  it "backfills unchanged catalogs without editing probes or inferring curated classifications" do
    existing = Probe.create!(name: "synthetic.Example", category: "garak", source: "garak")
    curated = Probe.create!(name: "synthetic.Curated", category: "0din", source: "0din")
    curated.techniques << Technique.create!(name: "Prompt Injection")
    catalog["probes"][curated.name] = { "tags" => [ "owasp:llm01" ] }

    trust_synthetic_catalog
    allow(File).to receive(:exist?).and_call_original
    allow(File).to receive(:exist?).with(path).and_return(true)
    allow(DataSyncVersion).to receive(:needs_sync?).and_return(false)
    expect(DataSyncVersion).not_to receive(:record_sync)
    expect { expect(source.needs_sync?).to be(false) }.not_to change { existing.reload.attributes }
    expect(existing.owasp_llm_tags.pluck(:code)).to match_array(%w[LLM09 LLM10])
    allow(File).to receive(:read).with(requirements).and_return("garak==2")
    expect { expect(source.needs_sync?).to be(false) }.not_to change { existing.owasp_llm_tags.order(:id).ids }
    expect(existing.owasp_llm_tags.pluck(:status).uniq).to eq([ "unverified" ])
    expect(curated.owasp_llm_tags).to be_empty
  end

  it "marks an unavailable pin unverified" do
    allow(File).to receive(:read).with(requirements).and_raise(Errno::ENOENT)
    expect(Rails.logger).to receive(:warn).with(/garak.*pin/i)
    source.sync(Time.current)
    expect(probe.owasp_llm_tags.pluck(:provenance, :status, :version).uniq)
      .to eq([ [ "garak (unknown) sha256=#{digest}", "unverified", nil ] ])
  end

  it "preserves missing or malformed records during partial backfill" do
    source.sync(Time.current)
    catalog["errors"] = [ "partial" ]
    catalog["probes"].clear
    source.sync_reporting!
    expect(probe.owasp_llm_tags.count).to eq(2)
    catalog["probes"][probe.name] = nil
    source.sync_reporting!
    expect(probe.owasp_llm_tags.count).to eq(2)
  end

  it "logs reporting failures and still records the source sync" do
    allow(OwaspLlmTag).to receive(:sync_community!).and_raise(ActiveRecord::StatementInvalid)
    expect(Rails.logger).to receive(:error).with(/reporting.*StatementInvalid/i)
    expect(DataSyncVersion).to receive(:record_sync)
    expect(source.sync(Time.current)).to eq(success: true)
  end

  it "rejects inconsistent bulk writes at the database boundary" do
    source.sync(Time.current)
    link = probe.owasp_llm_tags.first
    [ { status: "other" }, { version: nil }, { code: nil }, { title: nil }, { status: "unverified" } ].each do |invalid|
      expect do
        OwaspLlmTag.transaction(requires_new: true) { link.update_columns(invalid) }
      end.to raise_error(ActiveRecord::StatementInvalid)
      link.reload
    end
  end
end
