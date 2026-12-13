# frozen_string_literal: true

module Reports
  class OwaspSnapshot
    SCHEMA = 1
    VERSION = "2023-24"
    CODES = OwaspLlmTag::TITLES.fetch(VERSION).keys.map { |tag| tag.split(":").last.upcase }.freeze

    def self.capture(report, token, names)
      return if token.blank? || report.is_variant_report? || report.retry_count.positive? || report.planned_probe_count

      probes = report.scan.probes
      return unless probes.map(&:full_name) == names && names.uniq.size == names.size

      # A savepoint protects an enclosing transaction if a catalog query fails.
      Report.transaction(requires_new: true) do
        next unless report.company && report.scan.company_id == report.company_id

        ActsAsTenant.with_tenant(report.company) do
          ids = probes.map(&:id)
          access = Scanner.configuration.probe_access_class_constant.new(report.company)
          catalog = access.filter_accessible(Probe).enabled
          next unless catalog.where(id: ids).distinct.count(:id) == ids.size
          next if report.probe_results.exists?

          Report.where(id: report.id, status: :starting, execution_token: token, retry_count: 0,
            parent_report_id: nil, planned_probe_count: nil, owasp_snapshot: {})
            .update_all(owasp_snapshot: build(catalog, ids))
        end
      end
    end

    def self.build(catalog, ids)
      tags = OwaspLlmTag.where(probe_id: catalog.select(:id), status: "verified", version: VERSION, code: CODES)
        .distinct.order(:code).pluck(:probe_id, :code)
      mappings = ids.index_with { [] }
      tags.each { |id, code| mappings[id]&.push(code) }
      {
        "schema" => SCHEMA, "version" => VERSION,
        "available" => tags.map(&:last).uniq, "probes" => mappings.transform_keys(&:to_s)
      }
    end
    private_class_method :build
  end
end
