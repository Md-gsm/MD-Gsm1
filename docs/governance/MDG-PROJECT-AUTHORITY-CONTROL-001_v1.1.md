# MDG-PROJECT-AUTHORITY-CONTROL-001
## Project-wide Architecture Master Authority and Document Hierarchy — v1.1

| Field | Value |
|---|---|
| Document ID | MDG-PROJECT-AUTHORITY-CONTROL-001 |
| Version | 1.1 |
| Decision / reconciliation date | 2026-12-01 |
| Product Owner | @Md-gsm |
| Sole current governing Master | MDG-ARCH-MASTER-001 v3.0.4 |
| Master registration | PR #94 merged to main on 2026-11-24 |
| Merge commit | `0b28d427e6f3a682224e33eab087127cc303f4b2` |
| Main verification SHA | `ab61b5dd76d0eb18f081af0e42e10c04f3f40749` |
| Current baseline-registration successor | MDG-ARCH-BASELINE-REGISTRATION-001 v1.4 (carried in PR #92) |
| Status | OWNER-ACCEPTED AUTHORITY CONTROL; MASTER v3.0.4 REGISTERED IN MAIN; supporting-record correction in PR #92 |

## 1. Owner's authority decision

Effective 2026-11-24, **MDG-ARCH-MASTER-001 v3.0.4 is the sole accepted, official and governing Architecture/Accounting Master for the MD-Gsm project**.

All earlier Architecture Master versions, including v3.0.3, and prior baseline-registration records v1.0–v1.3 are historical work records. Their prior status statements remain evidence of the decisions and sequence at the time, but they do not define current authority.

The PR #94 "merge pending" wording in the older baseline-registration v1.3 and authority-control v1.0 records was stale. PR #94 merged on 2026-11-24; the main tree verified at `ab61b5dd76d0eb18f081af0e42e10c04f3f40749` includes the v3.0.4 artifact at `docs/architecture/MDG-ARCH-MASTER-001_v3.0.4.txt`.

## 2. How other project documents are treated

- Earlier Master versions and old registration records: historical snapshots only.
- Current subordinate architecture, module, security, accounting, operations and test artifacts: supporting work products. They remain usable only within their own stated scope and status, and must not contradict or supersede v3.0.4.
- Historical reports, workpapers, audit snapshots and PR descriptions: provenance/evidence only. Their historical conclusions are not automatically current.
- Where a current subordinate artifact conflicts with v3.0.4 or a later explicit Product Owner decision, it must be reconciled through a controlled successor or dated supersession notice. Do not silently rewrite historical snapshots.
- An owner-approved decision does not imply implementation, test PASS, evidence acceptance, independent review, gate passage or release authorization.

## 3. Current owner-recovery decision in v3.0.4

The initial Product Owner's identity remains immutable. Recovery must restore only the original AccountId and Product Owner binding.

Two alternative recovery methods are accepted:
1. A recovery code chosen by the Product Owner in the initial Setup Wizard. Only a salted, versioned verifier/hash is persisted; raw code is never logged or stored in plaintext.
2. A single-use Email OTP sent to the verified Product Owner email.

Email delivery uses one centrally managed Google/Gmail sender account owned by MD-Gsm. Store customers do not configure SMTP or sender credentials. The account and authorization are created/configured during final release preparation. No account, OAuth secret, token or production email service is created at this stage. The recovery code remains available if the central email service is unavailable.

Other user accounts remain recoverable/resettable only under Product Owner authority. Product Owner recovery does not require approval by the Product Owner account itself.

## 4. Registration and repository reconciliation

PR #94, branch `docs/official-master-v3.0.3-20261124` (historical branch name), merged to `main` on 2026-11-24T08:57:40Z at merge commit `0b28d427e6f3a682224e33eab087127cc303f4b2`. The current main verification SHA is `ab61b5dd76d0eb18f081af0e42e10c04f3f40749`; its tree contains the sole governing Master v3.0.4.

PR #92 is the active five-package implementation and status-reconciliation workstream. Its current controlled change archives and edits the same v3.0.4 Master file after following §1.7; it does not create a new Master or alternate authority.

The baseline-registration v1.4 and authority-control v1.1 successors are carried in PR #92. Main still physically contains the older v1.3/v1.0 support records until PR #92 merges; their stale registration wording does not change the already completed PR #94 Master registration.

## 5. Mandatory Master change procedure

For every change to the Master:
1. Create a complete, byte-identical, untouched copy of the entire current v3.0.4 file.
2. Record timestamp with timezone, reason, original and backup paths, byte length, source Git blob SHA and SHA-256 in adjacent metadata.
3. Preserve the backup as read-only historical evidence.
4. Apply the accepted changes directly to the same `docs/architecture/MDG-ARCH-MASTER-001_v3.0.4.txt` file.
5. Do not create a parallel Master, a replacement Master document or a new version unless the Product Owner explicitly directs it.

## 6. Authority and release boundary

This authority-control record does not authorize implementation changes beyond the accepted scope, SQL/DDL, schema migrations, production roles/grants/credentials, runtime activation, IdentityAccess G1, Organization G1, Posting Release, production migration or Go-Live. Independent technical review, exact-head CI, tests, evidence acceptance, legal/security review and release gates remain separate.

**END — MDG-PROJECT-AUTHORITY-CONTROL-001 v1.1**
