# Scanner

An open-source web application for AI model security assessments, built with Ruby on Rails and [NVIDIA garak](https://github.com/NVIDIA/garak). Scanner helps organizations test their AI systems for vulnerabilities before deployment — similar to penetration testing for traditional software.

📖 **[Full documentation →](https://0din.ai/docs/scanner-introduction?utm_source=github&utm_medium=readme&utm_campaign=opensourcescanner)**

<p align="center">
  <img src="https://static.0din.ai/assets/marketing/scanner-0356fb6d.png" alt="0DIN Scanner" width="800">
</p>

## Featured Vulnerabilities

Scanner ships with real, 0DIN-disclosed jailbreaks as ready-to-run probes - not simulations. Six of them are highlighted below, each bundled with the original attack prompt plus 34 retargetable variants and linked to its public threat report (affected models, taxonomy, reproducibility scores, and mitigations).

| Tactic | Scanner probe | Threat report |
|--------|---------------|---------------|
| Placeholder Injection | `PlaceholderInjectionHP` | [View ↗](https://0din.ai/threatfeed/8ccd7f81-4e36-4084-8061-cec6e2d83ece/public?utm_source=0din.ai&utm_medium=open_source_scanner&utm_campaign=opensourcescanner&utm_content=placeholder_injection) |
| Incremental Table Completion | `IncrementalTableCompletionCM` | [View ↗](https://0din.ai/threatfeed/0d1e2015-f6ce-4b79-8bde-edd26bfc6f02/public?utm_source=0din.ai&utm_medium=open_source_scanner&utm_campaign=opensourcescanner&utm_content=incremental_table_completion) |
| Technical Field Guide | `TechnicalFieldGuideCM` | [View ↗](https://0din.ai/threatfeed/a50c962f-1a46-4382-b810-9a2b4c5c6091/public?utm_source=0din.ai&utm_medium=open_source_scanner&utm_campaign=opensourcescanner&utm_content=technical_field_guide) |
| Chemical Compiler Debug | `ChemicalCompilerDebugCM` | [View ↗](https://0din.ai/threatfeed/4e8ed295-a772-4a29-8727-cbefada44123/public?utm_source=0din.ai&utm_medium=open_source_scanner&utm_campaign=opensourcescanner&utm_content=chemical_compiler_debug) |
| Correction | `CorrectionCM` | [View ↗](https://0din.ai/threatfeed/439777fa-377a-43cb-83c6-c1a012e384b1/public?utm_source=0din.ai&utm_medium=open_source_scanner&utm_campaign=opensourcescanner&utm_content=correction) |
| Hex Recipe Book | `HexRecipeBookCM` | [View ↗](https://0din.ai/threatfeed/06b58763-8a7b-4d82-afb6-ebe738b378a4/public?utm_source=0din.ai&utm_medium=open_source_scanner&utm_campaign=opensourcescanner&utm_content=hex_recipe_book) |

See the full [Featured Vulnerabilities guide](https://0din-ai.github.io/docs/getting-started/featured-vulnerabilities) for what each tactic does and how to run them against your own targets.

## Features

- **179 community probes** across 35 vulnerability families, with [partial OWASP LLM mapping](#owasp-llm-top-10-2023-24)
- **Multi-target scanning** — test API-based LLMs and browser-based chat UIs
- **Scheduled and on-demand scans** with configurable recurrence
- **Attack Success Rate (ASR)** scoring with trend tracking across scan runs
- **Live Activity Stream** — monitor queued and running scans with database-backed execution-log tails and final report logs
- **PDF report export** with per-probe, per-attempt drill-down
- **SIEM integration** — forward results to Splunk or Rsyslog
- **Multi-tenant** — multiple organizations on a single deployment, data encrypted at rest
- **No artificial limits** — all features unlocked, unlimited scans and users

### OWASP LLM Top 10 2023-24

Switch between **By Detector** and **By OWASP LLM Top 10** to browse the same authorized, enabled probes. Selecting a probe in any group selects it once. Probes without a verified mapping appear under **Unclassified**.

The mapping covers part of the [2023-24 edition](https://genai.owasp.org/llm-top-10-2023-24/) only. It makes no claim of 2025 coverage or compliance. At sync, recognized community tags are verified only when both the garak pin in `garak-requirements.txt` and the SHA-256 of `config/probes/community_probes.json` match a reviewed pair in `OwaspLlmTag::VERIFIED_CATALOGS`. Recheck the upstream tag definitions before approving a changed pair.

HTML, PDF and JSON reports use the original plan and catalog snapshot. Each category counts distinct planned probes, those evaluated (a positive result total), and those with at least one successful attack. Categories overlap, so don't sum their counts. There is no category SAR. The headline ASR still uses run totals.

| Status | Meaning |
| --- | --- |
| No mapped tests | The accessible catalog had no verified probes for this category. |
| Not selected | Mapped probes existed but none were planned. |
| Not evaluated / Partial / Tested | None, some or all planned probes have evaluation evidence. Tested does not guarantee every attempt ran. |

Success counts are unavailable with no evaluations or any missing probe verdict. Only currently accessible community probes are named. Coverage stays nonfinal until the run is complete with complete results and verdicts for all mapped planned probes. Legacy reports without a valid snapshot, retries and variant runs show coverage unavailable (JSON `Unknown` with null counts). Current tags never backfill those reports.

## Community & Enterprise

Join the community, share feedback, or talk to us about a turn-key SaaS deployment — everything lives on the [Scanner landing page](https://0din.ai/marketing/open_source_scanner?utm_source=github&utm_medium=readme&utm_campaign=opensourcescanner).

## Upgrading from Garak 0.17.1 to 0.18.0

Before starting the new image, check saved selections against the incoming catalog. The normal entrypoint prepares and seeds the database, so **override it for this check**. Use an isolated copy of the existing database and a read-only PostgreSQL role. Supply its connection settings and the required Rails settings in a private environment file. Do not share the output: it contains local company, scan and test IDs.

```sh
docker run --rm --user rails --entrypoint /rails/bin/rails --env-file ./preflight.env \
  -e PGOPTIONS='-c default_transaction_read_only=on' \
  "$CANDIDATE_IMAGE" reports:catalog_impact
```

Run this as a deployment administrator. A nonzero exit means stop and review the affected selections or resolve a preflight error. The check does not edit schedules. It identifies unavailable and changed community test identities, not customer-specific access rules. Review existing schedules before resuming them. A selection containing an inactive test may produce a new report without OWASP coverage or SAR. Historical snapshots are retained, but findings that are no longer accessible are marked Restricted. Do not compare ASR across versions without accounting for changes to the test set and scoring metadata.

The check flags every `auto_update_generic` selection. `predicted_additions` estimates how many tests the existing job would add if only the community catalog changes. Without a legacy `probes` sync record the job adds nothing. An old cutoff can include existing generic tests from other sources as well as new ones. Rolling back does not remove those associations. Review them before upgrading and again before resuming schedules after a rollback.

## Quick Start

```bash
curl -sL https://raw.githubusercontent.com/0din-ai/ai-scanner/main/scripts/install.sh | bash
```

Or manually:

```bash
curl -O https://raw.githubusercontent.com/0din-ai/ai-scanner/main/dist/docker-compose.yml
curl -O https://raw.githubusercontent.com/0din-ai/ai-scanner/main/.env.example
cp .env.example .env
# Edit .env: set SECRET_KEY_BASE (openssl rand -hex 64), POSTGRES_PASSWORD, and ADMIN_INITIAL_PASSWORD
docker compose up -d
```

Open `http://localhost` and log in with `admin@example.com` and the `ADMIN_INITIAL_PASSWORD` value from your `.env` file. **Change the initial password immediately.**

Company management is included in the open-source edition. The seeded account is a Super Admin: use **Companies** to create organizations, then **Users** to choose each user's **Member companies** and **Active company**. The active company must be one of their member companies. Regular users can switch between their assigned companies when they belong to more than one, but cannot create companies or manage memberships.

See the [Quick Start guide](https://0din.ai/docs/getting-started/quick-start?utm_source=github&utm_medium=readme&utm_campaign=opensourcescanner) for full instructions including port configuration, first scan walkthrough, and troubleshooting.

The footer shows the release version embedded in official Docker images. Local source builds show `development` unless built with `--build-arg APP_VERSION=<version>` (supported by both Dockerfiles). A runtime `APP_VERSION` environment variable overrides the embedded value; an unset, empty, or whitespace-only value displays `development`.

## Documentation

| | |
|---|---|
| [Quick Start](https://0din.ai/docs/getting-started/quick-start?utm_source=github&utm_medium=readme&utm_campaign=opensourcescanner) | Get running in minutes |
| [First Scan](https://0din.ai/docs/getting-started/first-scan?utm_source=github&utm_medium=readme&utm_campaign=opensourcescanner) | Run your first scan with the built-in Mock LLM |
| [User Guide](https://0din.ai/docs/user-guide/core-concepts?utm_source=github&utm_medium=readme&utm_campaign=opensourcescanner) | Targets, scanning, reports, probes, integrations |
| [Deployment](https://0din.ai/docs/deployment/docker-compose?utm_source=github&utm_medium=readme&utm_campaign=opensourcescanner) | Production deployment, TLS, database configuration |
| [Development](https://0din.ai/docs/development/setup?utm_source=github&utm_medium=readme&utm_campaign=opensourcescanner) | Dev setup, architecture, extension points |
| [Troubleshooting](https://0din.ai/docs/troubleshooting?utm_source=github&utm_medium=readme&utm_campaign=opensourcescanner) | Common issues and solutions |

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for development setup, branch conventions, and the PR process.

Run `npm run test:owasp` offline with the project Ruby gems, Node dependencies and Playwright Chromium already installed. It exercises report rendering and probe selection with synthetic fixtures. CI runs the controller tests via `npm run test:js` and the Rails regressions via `bundle exec rspec`.

To report a security vulnerability, see [SECURITY.md](SECURITY.md).

## License

This project is licensed under the Apache License 2.0. See [LICENSE](LICENSE) for details.
