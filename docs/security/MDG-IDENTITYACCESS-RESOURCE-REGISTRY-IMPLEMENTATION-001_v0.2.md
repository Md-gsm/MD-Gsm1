# IdentityAccess IA-G3 — Resource Registry and Resolver Reconciliation Record

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 |
| Version / Date | 0.2 / 2026-12-02 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | `security/o20-o21-final-closure` |
| Supersedes | v0.1 only for Migration-reservation reconciliation and current CI evidence |
| Status | PARTIAL — RESERVATIONS RECONCILED; SOURCE COVERAGE / OWNER RESOLVER ACCEPTANCE OPEN |
| Runtime | NOT_AUTHORIZED |

## 1. Reconciliation performed

The PR #92 branch was reconciled with merged PR #143 using a two-parent merge commit `bb7f374a344c4b885ee338e04f503245ade11028`. The merge preserved the PR #92 branch history and added the canonical main changes for Migration 0020 (Organization), 0021 (Platform.settings), 0022 (AuditSecurity ACK/receipt), and 0023–0028 (Catalog, Pricing, Inventory, Sales/Returns, Purchasing and Treasury), plus the untouched Migration Registry backup and updated checksums.

The branch now compares to main as **0 commits behind**. No product SQL, DDL, role/grant, production identity, seed or runtime activation was added.

## 2. Registry blocker reconciliation

The machine-readable IA-G3 registry was advanced to version `1.6.0-ia-g3-reservation-reconciliation`. Blocker text now acknowledges the canonical reservations instead of saying the migration slots are absent. Reservations do not imply physical-contract acceptance, SQL authorization, implementation or Runtime.

## 3. CI evidence boundary

The pre-merge code head `06b2f1ae9308de5ce155b52b95f5956bef0b57b2` had 20 successful checks, including Windows PostgreSQL migration validation. The reservation merge and registry reconciliation are documentation/metadata changes; CI must rerun on the new exact head before any evidence status is promoted. Prior CI does not transfer automatically.

## 4. IA-G3 remains open

The current R1 inventory has 42 resource entries. Only `persons.party` is mapped to a source-backed Resolver; its status remains MAPPED, not OWNER_ACCEPTED or runtime-eligible. Other entries remain schema-gated, source-missing, partial, host-pending or disabled by R1 policy. All permission entries remain non-runtime-eligible and `g1Authorized=false`.

Every owner module must publish its exact contract and source Resolver; tests must prove exact-row behavior, denial, unavailable/failure behavior, transaction binding, concurrency and no cross-owner data access. This record does not close IA-G3, IA-G7, G1 or Go-Live.

**Disposition: reservation reconciliation complete; IA-G3 implementation and technical acceptance are NOT complete.**

**END — MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 v0.2**
