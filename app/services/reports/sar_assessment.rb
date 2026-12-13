# frozen_string_literal: true

module Reports
  class SarAssessment
    def initialize(report, user)
      @report = report
      @user = user
    end

    # Only this projection is printable. Never serialize the evidence or votes.
    def call
      return unless ReportPolicy.new(@user, @report).sar?

      evidence = SarEvidence.read(@report)
      return unless evidence

      rows = evidence.fetch(:rows)
      positives = rows.select { |row| row[:any_detector_passed] }
      visible = accessible_probes.where(id: positives.pluck(:test)).pluck(:id).map(&:to_s).to_set
      ids = positives.filter_map { |row| row[:result_id] if visible.include?(row[:test]) }
      choices = confirmed_choices(ids, evidence.fetch(:digest))
      findings = positives.map.with_index(1) do |row, index|
        rule = SarCatalog::RULES[choices[row[:result_id]]]
        (rule || SarCatalog::UNRATED).except(:condition).merge(
          reference: format("F-%02d", index), attempts: row[:total], successful: row[:passed],
          status: visible.include?(row[:test]) ? (rule ? "Peer reviewed" : "Requires review") : "Restricted"
        )
      end
      {
        reference: alias_for("report", evidence[:run]), target: alias_for("target", evidence[:target_id]),
        started: evidence[:started], ended: evidence[:ended], generated: Time.current.utc.iso8601,
        processor: evidence[:processor], threshold: evidence[:threshold],
        catalog: SarCatalog::VERSION, catalog_digest: SarCatalog.digest, disclaimer: SarCatalog::DISCLAIMER,
        evaluated: rows.size, attempts: rows.sum { |row| row[:total] }, negative: rows.size - findings.size,
        findings: findings, conclusion: findings.empty? ? :no_signals : :review
      }
    end

    # Review-only metadata. Never include it in the printable projection.
    def review_items
      return unless ReportPolicy.new(@user, @report).review_sar?

      evidence = SarEvidence.read(@report)
      return unless evidence

      rows = evidence[:rows].select { |row| row[:any_detector_passed] }
      names = accessible_probes.where(id: rows.pluck(:test)).pluck(:id, :name).to_h.transform_keys(&:to_s)
      member = Membership.find_by!(user: @user, company_id: @report.company_id)
      latest = SarReview.where(membership: member, probe_result_id: rows.pluck(:result_id),
        evidence_digest: evidence[:digest], catalog_digest: SarCatalog.digest).group(:probe_result_id).maximum(:id)
      own = SarReview.where(id: latest.values).index_by(&:probe_result_id)
      rows.map.with_index(1) do |row, index|
        vote = own[row[:result_id]]
        { reference: format("F-%02d", index), name: names[row[:test]], result_id: row[:result_id],
          rule: vote&.rule_key, previous_id: vote&.id, evidence_digest: evidence[:digest],
          catalog_digest: SarCatalog.digest, membership_id: member.id }
      end
    end

    def review!(result_id:, rule_key:, evidence_digest:, catalog_digest:, form: nil)
      return false unless ReportPolicy.new(@user, @report).review_sar?
      return false unless SarCatalog::RULES.key?(rule_key) || rule_key == "withdraw"
      return false unless catalog_digest == SarCatalog.digest

      @report.with_lock do
        next false unless @report.sar_evidence_digest == evidence_digest

        member = Membership.lock.find_by(user_id: @user.id, company_id: @report.company_id)
        next false unless member && ReportPolicy.new(@user, @report).review_sar?
        if form
          latest = SarReview.where(membership: member, probe_result_id: result_id, evidence_digest: evidence_digest,
            catalog_digest: catalog_digest).maximum(:id)
          next false unless form.fetch(:membership_id) == member.id && form.fetch(:previous_id) == latest
        end

        evidence = SarEvidence.read(@report)
        row = evidence && evidence[:rows].find { |item| item[:result_id] == result_id && item[:any_detector_passed] }
        next false unless row && (rule_key == "withdraw" || accessible_probes.exists?(id: row[:test]))

        SarReview.create!(probe_result_id: result_id, membership: member, rule_key: rule_key,
          evidence_digest: evidence_digest, catalog_digest: catalog_digest)
        true
      end
    end

    private

    def accessible_probes
      access = Scanner.configuration.probe_access_class_constant.new(@report.company)
      access.filter_accessible(Probe).enabled
    end

    def confirmed_choices(ids, digest)
      # A membership removal cascades to its decisions. A second click from
      # one account is never a second reviewer. A disagreement vetoes a rating.
      decisions = SarReview.joins(membership: :user).where(memberships: { company_id: @report.company_id },
        probe_result_id: ids, evidence_digest: digest, catalog_digest: SarCatalog.digest)
        .select("DISTINCT ON (probe_result_id, memberships.user_id) sar_reviews.*, users.locked_at AS reviewer_locked_at")
        .order("probe_result_id, memberships.user_id, sar_reviews.id DESC")
      active = decisions.reject { |review| review.rule_key == "withdraw" }
      active.group_by(&:probe_result_id).transform_values do |votes|
        # A lock can prevent confirmation, but must never erase a disagreement.
        next unless votes.map(&:rule_key).uniq.one?

        unlocked = votes.count { |vote| !User.new(locked_at: vote.reviewer_locked_at).access_locked? }
        votes.first.rule_key if unlocked >= 2
      end
    end

    def alias_for(kind, value)
      data = [ @report.company_id, kind, value ].join(":")
      OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, data).first(16).upcase
    end
  end
end
