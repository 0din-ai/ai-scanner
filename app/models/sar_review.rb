# frozen_string_literal: true

class SarReview < ApplicationRecord
  belongs_to :probe_result
  belongs_to :membership
  validates :evidence_digest, :catalog_digest, presence: true
  validates :rule_key, inclusion: { in: Reports::SarCatalog::RULES.keys + [ "withdraw" ] }
  validate :same_tenant

  def readonly?
    persisted?
  end

  private

  def same_tenant
    tenant = ActsAsTenant.current_tenant
    unless tenant && membership&.company_id == tenant.id && probe_result&.report&.company_id == tenant.id
      errors.add(:membership, :invalid)
    end
  end
end
