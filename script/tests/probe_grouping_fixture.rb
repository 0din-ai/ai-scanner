# Render the real partial without booting Rails or connecting to a database.
require "bigdecimal"
require "action_view"
require "action_controller"
require "json"
require_relative "../../app/helpers/scan_helper"

class ApplicationRecord
  def self.belongs_to(*) = nil
end
require_relative "../../app/models/owasp_llm_tag"

class OwaspLlmTag
  def self.where(probe_id:, status:, version:)
    raise "out-of-scope metadata" unless probe_id.sort == [ 1, 2, 3, 4, 6 ]
    rows = [
      [ 1, "verified", "2023-24", "LLM01" ],
      [ 1, "verified", "2023-24", "LLM01" ],
      [ 1, "verified", "2023-24", "LLM02" ],
      [ 2, "unverified", "2023-24", "LLM03" ],
      [ 3, "verified", "other", "LLM04" ],
      [ 4, "verified", "2023-24", "LLM99" ],
      [ 5, "verified", "2023-24", "LLM05" ]
    ]
    result = rows.filter_map { |id, s, v, code| [ id, code ] if probe_id.include?(id) && s == status && v == version }
    Object.new.tap { |relation| relation.define_singleton_method(:pluck) { |*| result } }
  end
end

Probe = Data.define(:id, :name, :detector_id, :input_tokens)
probes = %w[Shared Unknown Old Invalid Restricted Untagged].each_with_index.map { |name, i| Probe.new(i + 1, name, 1, 10) }
view = ActionView::Base.with_empty_template_cache.with_view_paths([ "app/views/admin/scans" ])
view.extend(ScanHelper)
view.define_singleton_method(:variant_eligible_probe_ids) { Set.new }
view.define_singleton_method(:policy_scope) { |_| Struct.new(:enabled).new(probes.reject { |probe| probe.id == 5 }) }
stimulus = Gem::Specification.find_by_name("stimulus-rails").full_gem_path
selected = ARGV.empty? ? [ probes.first, probes[4] ] : probes.select { |probe| ARGV.include?(probe.id.to_s) }
pages = %w[edit copy].to_h do |mode|
  scan = Struct.new(:probes, :persisted?, :auto_update_generic).new(selected, mode == "edit", false)
  builder = ActionView::Helpers::FormBuilder.new("scan", scan, view, {})
  html = view.render(partial: "probe_selection", locals: {
    scan: scan, f: builder, default_probe_ids: Set[2],
    probe_categories: { "Curated" => { probes: [ probes.last ] } },
    community_categories: { "Example" => { probes: probes.take(4) } }
  })
  [ mode, html ]
end
puts JSON.generate(pages.merge(stimulus: "#{stimulus}/app/assets/javascripts/stimulus.js"))
