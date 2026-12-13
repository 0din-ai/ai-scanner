# frozen_string_literal: true

class AddSarEvidenceDigestToReports < ActiveRecord::Migration[8.1]
  def change
    add_column :reports, :sar_evidence_digest, :string
  end
end
