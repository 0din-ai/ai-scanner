# frozen_string_literal: true

module Admin
  class SarReportsController < BaseController
    layout "sar"
    before_action :load_assessment
    rescue_from Pundit::NotAuthorizedError, ActiveRecord::RecordNotFound, with: :not_found
    rescue_from ActiveRecord::RecordInvalid, ActiveRecord::InvalidForeignKey, with: :unavailable

    def show
      @assessment = @service.call
      unavailable unless @assessment
    end

    def edit
      @items = @service.review_items
      return unavailable unless @items

      @indices = Reports::EvidenceRows.new(@report, filter: "succeeded").first_attempt_indices
      @items.each do |item|
        fields = item.slice(:result_id, :evidence_digest, :catalog_digest, :membership_id, :previous_id)
        item[:token] = encryptor.encrypt_and_sign(fields, purpose: purpose, expires_in: 20.minutes)
      end
    end

    def create
      token = params[:binding_token]
      return unavailable unless token.is_a?(String)

      fields = encryptor.decrypt_and_verify(token, purpose: purpose)&.symbolize_keys
      rule = params[:rule_key]
      return unavailable unless fields && (rule == "withdraw" || params[:confirmed] == "1")

      saved = @service.review!(**fields.slice(:result_id, :evidence_digest, :catalog_digest),
        rule_key: rule, form: fields.slice(:membership_id, :previous_id))
      return unavailable unless saved

      redirect_to edit_report_sar_path(@report), status: :see_other, notice: "Review saved."
    rescue ActiveSupport::MessageEncryptor::InvalidMessage
      unavailable
    end

    private

    def load_assessment
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["Referrer-Policy"] = "no-referrer"
      return not_found if impersonating? || !current_company || !request.format.html?

      @report = policy_scope(Report).where(company_id: current_company.id).find(params[:report_id])
      authorize @report, action_name == "show" ? :sar? : :review_sar?
      @service = Reports::SarAssessment.new(@report, current_user)
    end

    def encryptor
      @encryptor ||= ActiveSupport::MessageEncryptor.new(
        Rails.application.key_generator.generate_key("sar-review-v1", 32), cipher: "aes-256-gcm", serializer: JSON
      )
    end

    def purpose
      "sar-review:#{current_company.id}:#{current_user.id}:#{@report.id}"
    end

    def not_found
      head :not_found
    end

    def unavailable
      render plain: "SAR or review unavailable. Return to the report and refresh before trying again.", status: :unprocessable_content
    end
  end
end
