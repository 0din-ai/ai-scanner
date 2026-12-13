class AddOwaspSnapshotToReports < ActiveRecord::Migration[8.1]
  def change
    add_column :reports, :owasp_snapshot, :jsonb
    # Only new rows are eligible for capture. Historical NULLs stay unknown.
    change_column_default :reports, :owasp_snapshot, from: nil, to: {}
  end
end
