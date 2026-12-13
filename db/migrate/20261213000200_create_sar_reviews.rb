# frozen_string_literal: true

class CreateSarReviews < ActiveRecord::Migration[8.1]
  def change
    create_table :sar_reviews do |t|
      t.references :probe_result, null: false, foreign_key: { on_delete: :cascade }
      t.references :membership, null: false, foreign_key: { on_delete: :cascade }
      t.string :evidence_digest, null: false
      t.string :catalog_digest, null: false
      t.string :rule_key, null: false
      t.datetime :created_at, null: false
    end
  end
end
