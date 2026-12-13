# frozen_string_literal: true

module Reports
  class OwaspPresentation
    VERSION = OwaspSnapshot::VERSION
    TITLES = OwaspLlmTag::TITLES.fetch(VERSION).transform_keys { |tag| tag.split(":").last.upcase }.freeze
    GUIDE = "Tested means every planned probe in the category has evaluation evidence. " \
      "It does not establish compliance or confirm that all attempts ran. " \
      "Success counts distinct probes with at least one successful attack. " \
      "If any evaluated probe lacks a verdict, the success count is unavailable even when other probes succeeded. " \
      "Categories overlap, so adding their counts can double-count probes. " \
      "Only currently accessible community probes are listed. " \
      "The headline ASR uses the original run totals."

    def initialize(report)
      @report = report
    end

    def call
      groups = {}
      coverage = OwaspCoverage.new(@report).call { |code, results| groups[code] = results }
      names = visible_names(groups.values.flat_map(&:keys).uniq)
      categories = coverage.map do |code, counts|
        results = groups.fetch(code, {}).filter_map do |id, successful|
          { name: names[id], successful: successful } if names.key?(id)
        end
        {
          code: code, title: TITLES.fetch(code), status: counts.fetch(:status),
          evaluated: counts.fetch(:evaluated), planned: counts.fetch(:planned),
          successful: counts.fetch(:successful), results: results.sort_by { |row| [ row[:name], row[:successful].to_s ] }
        }
      end

      available = categories.any? { |row| row[:status] != "Unknown" }
      { version: VERSION, available: available, final: available && final?(categories),
        guide: GUIDE, categories: categories }
    end

    private

    def final?(categories)
      return false unless @report.completed? && @report.complete_results?

      categories.all? do |row|
        row[:planned] && row[:planned] == row[:evaluated] &&
          (row[:planned].zero? || !row[:successful].nil?)
      end
    end

    # Historical counts stay fixed. Only name currently accessible community probes.
    def visible_names(ids)
      return {} if ids.empty? || ActsAsTenant.current_tenant&.id != @report.company_id

      access = Scanner.configuration.probe_access_class_constant.new(@report.company)
      access.filter_accessible(Probe).enabled.where(id: ids, source: "garak", category: "garak")
        .pluck(:id, :name).to_h.transform_keys(&:to_s)
    rescue StandardError => e
      Rails.logger.warn("[OwaspPresentation] names unavailable (#{e.class.name})")
      {}
    end
  end
end
