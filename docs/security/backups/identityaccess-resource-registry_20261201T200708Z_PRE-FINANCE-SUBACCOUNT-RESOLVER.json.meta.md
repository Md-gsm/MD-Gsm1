# Backup metadata

- Source: `docs/security/identityaccess-resource-registry.json`
- Source ref: `security/o20-o21-final-closure`
- Source blob SHA-1: `c74098949b22398e385cb6c109debc5f1d48196e`
- Source commit: `47dc2f9a8d81f4d9c4d91850a5663425a06be8f3`
- Backup created: `2026-12-01T20:07:08.918Z`
- Reason: Preserve the complete IA-G3 v1.2 machine-readable registry before recording the Finance-owned Party subaccount disposable-only Resolver.
- Change boundary: Byte-for-byte copy of the v1.2 registry. The new status proves a read-only Finance Party subaccount lookup only against an existing disposable PostgreSQL schema. It does not activate `finance.read`, resolve Ledger/Voucher/FiscalPeriod/balances, authorize production SQL, production host registration, G1, Runtime, merge or Go-Live.
