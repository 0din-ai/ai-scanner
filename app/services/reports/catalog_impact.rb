# frozen_string_literal: true

module Reports
  # Compare stored selections with the incoming catalog before starting the
  # application. No synchronization, schedule changes or report writes here.
  class CatalogImpact
    def self.read_only?
      ApplicationRecord.connection.select_value("SHOW transaction_read_only") == "on"
    end

    def self.call(catalog)
      company = ActsAsTenant.current_tenant
      raise ArgumentError, "Company required" unless company

      entries = catalog["probes"] if catalog.is_a?(Hash)
      unless entries.is_a?(Hash) && entries.any? && catalog["errors"].blank? && entries.values.all? { |item| valid?(item) }
        raise ArgumentError, "Invalid or incomplete community catalog"
      end

      affected = []
      forecast = nil
      Scan.where(company_id: company.id).includes(:probes).find_each do |scan|
        unavailable = []
        changed = []
        scan.probes.each do |probe|
          next unless probe.source == "garak" && probe.category == "garak"

          item = entries[probe.name]
          unavailable << probe.id unless item && item["active"]
          changed << probe.id if item && item["guid"] != probe.guid
        end
        next if unavailable.empty? && changed.empty? && !scan.auto_update_generic?

        row = { scan_id: scan.id, scheduled: scan.scheduled?, unavailable_ids: unavailable.sort, changed_ids: changed.sort }
        if scan.auto_update_generic?
          ids, new_count = forecast ||= generic_candidates(entries)
          row[:auto_update_generic] = true
          row[:predicted_additions] = new_count + (ids - scan.probes.map(&:id)).size
        end
        affected << row
      end
      affected
    end

    # Mirror the existing job's legacy cutoff; never infer one from a source-specific sync.
    def self.generic_candidates(entries)
      sync = DataSyncVersion.latest_for_type("probes")
      return [ [], 0 ] unless sync

      start = sync.metadata&.dig("sync_start")
      cutoff = start ? Time.zone.parse(start) : sync.synced_at
      raise ArgumentError, "Invalid legacy sync date" unless cutoff && cutoff <= Time.current

      active = entries.filter_map { |name, item| name if item["active"] && !name.end_with?("CM", "HP") }
      community = Probe.where(category: "garak", name: active)
      existing = community.where("created_at >= ?", cutoff).ids
      other = Probe.enabled.by_category(:generic).where.not(source: "garak").where("created_at >= ?", cutoff).ids
      [ existing | other, (active - community.pluck(:name)).size ]
    end
    private_class_method :generic_candidates

    def self.valid?(item)
      item.is_a?(Hash) && [ true, false ].include?(item["active"]) && item["guid"].is_a?(String) && item["guid"].present?
    end
    private_class_method :valid?
  end
end
