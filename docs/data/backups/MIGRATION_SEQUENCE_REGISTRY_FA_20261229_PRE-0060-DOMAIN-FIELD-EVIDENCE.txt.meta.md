# Registry backup metadata

- Captured date: 2026-12-29
- Source: `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md`
- Source branch: `accounting/coa-full-domain-evidence-0060-20261229`
- Source main commit: `b0412b87a01068728be2e04b6fa1a7aa029d645a`
- Purpose: Preserve the exact Migration registry before adding the Migration 0060 Domain Canonical field-evidence implementation row.
- Change boundary: The live registry adds only the Migration 0060 row; existing Migration 0057, 0058 and 0059 SQL source entries are not edited.
- Dependent implementation: `database/migrations/0060_accounting_coa_domain_field_evidence.sql`
- Migration 0060 SQL SHA-256: `88047dd6858745557d122d62789ebcc777b455bbe753059624c4532f048dcf33`
- Verification state: The implementation is in a draft branch. Exact-head static, PostgreSQL 18 Linux/Windows, replay/checksum and independent supervisor review remain pending.
- Safety boundary: This backup and registry entry do not authorize production database apply, Manual ALLOW seeding, Automatic Posting activation, Posting Release or Go-Live.
