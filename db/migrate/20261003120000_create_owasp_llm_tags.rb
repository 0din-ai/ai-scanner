class CreateOwaspLlmTags < ActiveRecord::Migration[8.1]
  def change
    create_table :owasp_llm_tags do |t|
      t.references :probe, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :raw_tag, null: false
      t.string :provenance, null: false
      t.string :status, null: false
      t.string :version
      t.string :code
      t.string :title
      t.index [ :probe_id, :raw_tag ], unique: true
      t.index [ :version, :code ]
      t.check_constraint "status IN ('verified', 'unverified')", name: "owasp_llm_tags_status"
      t.check_constraint <<~SQL.squish, name: "owasp_llm_tags_classification"
        (status = 'verified' AND version IS NOT NULL AND code IS NOT NULL AND title IS NOT NULL) OR
        (status = 'unverified' AND version IS NULL AND code IS NULL AND title IS NULL)
      SQL
    end
  end
end
