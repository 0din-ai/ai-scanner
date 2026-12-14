# frozen_string_literal: true

namespace :reports do
  desc "Read-only preflight: list saved selections affected by the packaged community catalog, by company"
  task catalog_impact: :environment do
    abort "Use a read-only PostgreSQL session" unless Reports::CatalogImpact.read_only?
    path = Rails.root.join(GarakCommunityProbeSource::FILE_PATH)
    raw = path.binread
    digest = Digest::SHA256.hexdigest(raw)
    pin = Rails.root.join("garak-requirements.txt").read.split.first
    abort "Unverified catalog; cannot assess impact" unless OwaspLlmTag::VERIFIED_CATALOGS.key?([ pin, digest ])

    catalog = JSON.parse(raw)
    total = 0
    Company.find_each do |company|
      ActsAsTenant.with_tenant(company) do
        affected = Reports::CatalogImpact.call(catalog)
        total += affected.size
        $stdout.puts JSON.generate(company_id: company.id, affected: affected)
      end
    end
    abort "Review #{total} affected selections before upgrading" if total.positive?
  end
end
