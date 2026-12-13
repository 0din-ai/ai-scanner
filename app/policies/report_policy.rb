# frozen_string_literal: true

class ReportPolicy < TenantScopedPolicy
  def sar?
    tenant = ActsAsTenant.current_tenant
    user.present? && !user.access_locked? && tenant.present? && same_company? && tenant.id == record.company_id &&
      user.companies.exists?(tenant.id) && show?
  end

  def review_sar?
    sar? && evidence? && attempt_content?
  end

  def stop?
    true
  end

  def asr_history?
    true
  end

  def progress?
    true
  end

  def top_probes?
    true
  end

  def probes_tab?
    true
  end

  def json_export?
    show?
  end

  def evidence?
    true
  end

  def evidence_attempt?
    true
  end

  def attempt_content?
    true
  end

  def probe_attempts?
    true
  end

  def batch_stop?
    true
  end

  def batch_destroy?
    true
  end
end
