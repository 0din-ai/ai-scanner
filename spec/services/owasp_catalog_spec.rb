# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Checked-in OWASP catalog" do
  it "requires the reviewed pin and exact file bytes to verify community tags" do
    path = Rails.root.join(GarakCommunityProbeSource::FILE_PATH)
    digest = Digest::SHA256.file(path).hexdigest
    pin = "garak==0.17.1"
    expect(OwaspLlmTag::VERIFIED_CATALOGS.fetch([ pin, digest ])).to eq("2023-24")

    probe = create(:probe, category: "garak", name: "adaptive_attacks.AdaptiveAttacks")
    GarakCommunityProbeSource.new.sync_reporting!
    tag = probe.owasp_llm_tags.find_by!(raw_tag: "owasp:llm01")
    expect(tag.attributes.values_at("provenance", "status", "version", "code"))
      .to eq([ "#{pin} sha256=#{digest}", "verified", "2023-24", "LLM01" ])

    changed = path.binread + "\n"
    OwaspLlmTag.sync_community!(JSON.parse(changed).fetch("probes"),
      digest: Digest::SHA256.hexdigest(changed), partial: true)
    expect(tag.reload.attributes.values_at("status", "version", "code", "title"))
      .to eq([ "unverified", nil, nil, nil ])
  end
end
