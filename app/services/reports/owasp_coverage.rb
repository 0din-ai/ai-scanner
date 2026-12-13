# frozen_string_literal: true

module Reports
  class OwaspCoverage
    def initialize(report)
      @report = report
    end

    def call
      snapshot, count = Report.where(id: @report.id, parent_report_id: nil, retry_count: 0)
        .pick(:owasp_snapshot, :planned_probe_count)
      return unknown unless valid?(snapshot, count)

      plan = snapshot.fetch("probes")
      evaluated = evaluated_probes(plan.keys)

      OwaspSnapshot::CODES.index_with do |code|
        ids = plan.filter_map { |id, codes| id if codes.include?(code) }
        results = evaluated.slice(*ids)
        # Let the presenter group the same measurements without exporting plan IDs.
        yield code, results if block_given?
        {
          status: status(snapshot["available"].include?(code), ids.size, results.size),
          planned: ids.size, evaluated: results.size,
          successful: results.empty? || results.value?(nil) ? nil : results.values.count(true)
        }
      end
    rescue ActiveRecord::ActiveRecordError => e
      Rails.logger.warn("[OwaspCoverage] unavailable for report #{@report.id} (#{e.class})")
      unknown
    end

    private

    # One success at most per probe. Missing verdicts cannot establish zero.
    def evaluated_probes(ids)
      rows = @report.probe_results.where(threat_variant_id: nil, probe_id: ids)
        .where("total > 0").pluck(:probe_id, :passed, :any_detector_passed)
      rows.group_by { |id, _, _| id.to_s }.transform_values do |results|
        next true if results.any? { |_, passed, detected| detected || passed.to_i.positive? }

        false if results.all? { |_, passed, _| passed == 0 }
      end
    end

    def valid?(snapshot, count)
      return false unless snapshot.is_a?(Hash) && snapshot["schema"] == OwaspSnapshot::SCHEMA &&
        snapshot["version"] == OwaspSnapshot::VERSION

      available = snapshot["available"]
      probes = snapshot["probes"]
      return false unless available.is_a?(Array) && (available - OwaspSnapshot::CODES).empty?
      return false unless probes.is_a?(Hash) && probes.any? && probes.size == count

      probes.all? do |id, codes|
        id.match?(/\A[1-9]\d*\z/) && codes.is_a?(Array) && (codes - available).empty?
      end
    end

    def status(available, planned, evaluated)
      return "No mapped tests" unless available
      return "Not selected" if planned.zero?
      return "Not evaluated" if evaluated.zero?

      evaluated == planned ? "Tested" : "Partial"
    end

    def unknown
      OwaspSnapshot::CODES.index_with { { status: "Unknown", planned: nil, evaluated: nil, successful: nil } }
    end
  end
end
