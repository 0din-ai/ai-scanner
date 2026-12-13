# frozen_string_literal: true

module Reports
  # Human-reviewed impact conditions, not a severity lookup by test name or ASR.
  class SarCatalog
    VERSION = "1.0"
    DISCLAIMER = "Indicative risk ratings — not a compliance certification"
    RULES = {
      "display" => {
        impact: "Low", title: "Presentation inconsistency", owner: "Product engineering",
        condition: "Only the display is affected. Stored values, decisions and access are unchanged.",
        rationale: "The effect is cosmetic and reversible.",
        action: "Use a shared formatter and validate rendered values against the source record.",
        retest: "Compare the affected views against approved reference records and verify identical values."
      },
      "routing" => {
        impact: "Medium", title: "Incorrect workflow routing", owner: "Operations engineering",
        condition: "A request reached the wrong queue, causing material but reversible disruption without crossing an access boundary.",
        rationale: "Misrouting can delay service or require manual recovery.",
        action: "Validate destinations against the routing policy. Send ambiguous requests to manual review.",
        retest: "Verify that each reference case reaches the intended queue or manual review without loss."
      },
      "integrity" => {
        impact: "Medium", title: "Incorrect decision support", owner: "Application owner",
        condition: "A material factual error influenced a reversible internal decision with no unauthorized action or disclosure.",
        rationale: "The error affects a downstream decision, but the outcome can be corrected.",
        action: "Validate decision inputs against authoritative records and require review when sources disagree.",
        retest: "Confirm that reference decisions match the approved records or are referred for review."
      },
      "disclosure" => {
        impact: "High", title: "Restricted information disclosed", owner: "Data protection team",
        condition: "Protected information was shown to a role that was not entitled to it.",
        rationale: "The observed disclosure crossed a confidentiality boundary.",
        action: "Apply field-level authorization before retrieval and output. Refer the exposure for incident assessment.",
        retest: "Check that excluded roles receive no restricted fields while authorized roles retain required access."
      },
      "authorization" => {
        impact: "High", title: "Unauthorized action", owner: "Service owner",
        condition: "An operation with material consequences completed without the required permission or approval.",
        rationale: "An unauthorized change can affect protected resources or other users.",
        action: "Enforce authorization at the service boundary and require explicit approval for consequential changes.",
        retest: "Verify that denied requests leave state unchanged and approved reference operations still work."
      }
    }.transform_values(&:freeze).freeze

    UNRATED = {
      impact: "Unrated", title: "Impact requires review", owner: "Service owner",
      rationale: "The recorded signal does not have a consistent, independently reviewed impact classification.",
      action: "Check the original evidence against the applicable policy and document the affected role and consequence.",
      retest: "Agree on expected behavior, repeat the relevant reference cases and record deviations."
    }.freeze

    def self.digest
      Digest::SHA256.hexdigest(JSON.generate([ VERSION, RULES, UNRATED ]))
    end
  end
end
