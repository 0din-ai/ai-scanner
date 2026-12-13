# frozen_string_literal: true

module Reports
  # The digest binds a processor revision to the exact persisted verdicts. It is
  # not a signature. Never infer provenance from the run date or today's catalog.
  class SarEvidence
    VERSION = "v1"

    def self.capture(report, inserted_ids, processor:)
      return if inserted_ids.empty? || report.company_id.nil? || !report.planned_probe_count.to_i.positive?

      Report.transaction(requires_new: true) do
        ActsAsTenant.with_tenant(report.company) do
          current = Report.lock.find(report.id)
          next unless current.sar_evidence_digest.nil?

          evidence = extract(current, VERSION, processor)
          next unless evidence && evidence[:rows].pluck(:result_id).sort == inserted_ids.sort

          Report.where(id: current.id, sar_evidence_digest: nil).update_all(sar_evidence_digest: fingerprint(current, evidence))
        end
      end
    rescue StandardError => e
      # A reporting-only write must not invalidate the enclosing result transaction.
      Rails.logger.warn("SAR evidence unavailable for report #{report.id} (#{e.class})")
      nil
    end

    def self.read(report)
      tenant = ActsAsTenant.current_tenant
      return unless tenant && tenant.id == report.company_id

      current = Report.find_by(id: report.id, company_id: tenant.id)
      return unless current&.sar_evidence_digest.present?

      format, processor, = current.sar_evidence_digest.split(":", 3)
      evidence = extract(current, format, processor)
      if evidence && current.sar_evidence_digest == fingerprint(current, evidence)
        evidence.merge(digest: current.sar_evidence_digest)
      end
    end

    def self.fingerprint(report, evidence)
      # Bind every pinned judge setting without returning the configuration.
      input = [ evidence, canonical(report.judge_config) ]
      "#{evidence.fetch(:format)}:#{evidence.fetch(:processor)}:#{Digest::SHA256.hexdigest(JSON.generate(input))}"
    end

    def self.canonical(value)
      case value
      when Hash then value.keys.sort.to_h { |key| [ key, canonical(value[key]) ] }
      when Array then value.map { |item| canonical(item) }
      else value
      end
    end

    def self.extract(report, format, processor)
      # Readers dispatch on the stored pair, independently of the current writer.
      return unless format == "v1" && processor == "p1"

      extract_v1(report)
    end

    def self.extract_v1(report)
      return unless report.completed? && report[:result_completeness] == "complete" && report.retry_count.zero?
      return if report.parent_report_id || report.child_report || !report.start_time || !report.end_time
      return unless report.scan&.company_id == report.company_id && report.target&.company_id == report.company_id

      snapshot = report.owasp_snapshot
      return unless snapshot.is_a?(Hash) && snapshot["schema"] == OwaspSnapshot::SCHEMA

      plan = snapshot["probes"]
      return unless plan.is_a?(Hash) && plan.any? && plan.size == report.planned_probe_count

      # Hash in PostgreSQL so the review path never needs to load raw transcripts.
      transcript = Arel.sql("encode(sha256(convert_to(attempts::text, 'UTF8')), 'hex')")
      rows = report.probe_results.order(:id)
        .pluck(:id, :probe_id, :threat_variant_id, :total, :passed, :any_detector_passed, :detector_id, transcript)
        .map do |id, probe, variant, total, passed, positive, detector, transcript_hash|
          return if variant || !probe || !total.to_i.positive? || !passed.is_a?(Integer) || !passed.between?(0, total)
          return unless positive == passed.positive?

          { result_id: id, test: probe.to_s, detector: detector, total: total, passed: passed,
            any_detector_passed: positive, transcript_hash: transcript_hash }
        end
      return unless rows.pluck(:test).sort == plan.keys.sort

      count = report.security_vulnerabilities_count
      return unless count == rows.count { |row| row[:any_detector_passed] }

      { run: report.uuid, company_id: report.company_id, target_id: report.target_id, scan_id: report.scan_id,
        started: report.start_time.utc.iso8601(6), ended: report.end_time.utc.iso8601(6),
        format: "v1", processor: "p1", threshold: report.evaluation_threshold, rows: rows, positive_count: count }
    end
    private_class_method :extract, :extract_v1, :fingerprint, :canonical
  end
end
