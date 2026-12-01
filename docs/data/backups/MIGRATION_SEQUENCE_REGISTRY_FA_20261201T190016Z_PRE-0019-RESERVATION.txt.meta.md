# Backup metadata

- Source: `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md`
- Source ref: `main`
- Source blob SHA-1: `7356ffe2a59c967c30206a6b0a2d64a5143606d2`
- Source commit: `f937d320bdd6ebb35344255b979764eaac79057e`
- Backup created: `2026-12-01T19:00:16.907Z`
- Reason: Preserve the complete untouched canonical Migration Sequence Registry immediately before adding the WG-0 reservation proposal for Organization Migration 0019.
- Change boundary: This backup is an exact byte-for-byte copy of the pre-0019 canonical registry. The proposed row reserves only the four O20-E core Branch/Warehouse/assignment tables and local constraints. Migration 0018 remains unchanged and separate. The 0019 reservation becomes canonical only after the registry-only WG-0 PR is merged. No product SQL file, SQL authoring permission, production DDL/apply, production principal/grant/credential, runtime, G1 or Go-Live is created or authorized. Only a separate owner-authorized, marker-guarded test fixture and isolated proof may be authored.
