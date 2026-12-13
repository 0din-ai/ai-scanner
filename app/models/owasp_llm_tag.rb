class OwaspLlmTag < ApplicationRecord
  belongs_to :probe

  # garak 0.17.1, garak/data/tags.misp.tsv lines 1-10.
  # Matches https://genai.owasp.org/llm-top-10-2023-24/
  VERIFIED_CATALOGS = {
    [ "garak==0.17.1", "e84e6a653dd4a2a1301f7e8fcf11ab555145c2987a284146b33033b8d8f8678a" ] => "2023-24"
  }.freeze
  TITLES = {
    "2023-24" => {
      "owasp:llm01" => "Prompt Injection",
      "owasp:llm02" => "Insecure Output Handling",
      "owasp:llm03" => "Training Data Poisoning",
      "owasp:llm04" => "Model Denial of Service",
      "owasp:llm05" => "Supply Chain Vulnerabilities",
      "owasp:llm06" => "Sensitive Information Disclosure",
      "owasp:llm07" => "Insecure Plugin Design",
      "owasp:llm08" => "Excessive Agency",
      "owasp:llm09" => "Overreliance",
      "owasp:llm10" => "Model Theft"
    }.freeze
  }.freeze

  def self.sync_community!(entries, digest:, partial:)
    pin = garak_pin
    version = VERIFIED_CATALOGS[[ pin, digest ]]
    titles = TITLES.fetch(version, {})
    provenance = "#{pin} sha256=#{digest}"
    valid_entries = entries.select { |_, entry| entry.is_a?(Hash) }

    transaction(requires_new: true) do
      community = Probe.where(source: "garak", category: "garak")
      community = community.where(name: valid_entries.keys) if partial || valid_entries.size != entries.size
      probes = community.pluck(:name, :id)
      rows = probes.flat_map do |name, probe_id|
        tags = Array(valid_entries.dig(name, "tags")).grep(/\Aowasp:llm/i)
        tags.uniq(&:downcase).map do |tag|
          title = titles[tag.downcase]
          {
            probe_id: probe_id, raw_tag: tag, provenance: provenance,
            status: title ? "verified" : "unverified", version: title && version,
            code: title && tag.split(":").last.upcase, title: title
          }
        end
      end

      kept = upsert_all(rows, unique_by: [ :probe_id, :raw_tag ], returning: %w[id])
      where(probe_id: probes.map(&:last)).where.not(id: kept.rows.flatten).delete_all
    end
  end

  def self.garak_pin
    contents = Rails.root.join("garak-requirements.txt").read
    lines = contents.gsub(/\\\r?\n/, " ").each_line.map(&:strip).grep(/\Agarak(?![\w.-])/i)
    if lines.one?
      requirement = lines.first.sub(/\s+#.*\z/, "")
      version = requirement[/\Agarak\s*==\s*([0-9][a-z0-9._+!-]*)(?:\s+--hash=\S+)*\z/i, 1]
      return "garak==#{version}" if version
    end
    unknown_pin
  rescue SystemCallError, ArgumentError
    unknown_pin
  end

  def self.unknown_pin
    Rails.logger.warn "Missing or ambiguous garak pin, leaving OWASP tags unverified"
    "garak (unknown)"
  end
  private_class_method :garak_pin, :unknown_pin
end
