# MDG-ARCH-BASELINE-REGISTRATION-001
## Architecture Master Acceptance and Repository Registration Record — Version 1.4

| Field | Value |
|---|---|
| Document ID | MDG-ARCH-BASELINE-REGISTRATION-001 |
| Version | 1.4 |
| Decision / record date | 2026-12-01 |
| Owner | Product Owner — @Md-gsm |
| Status | **OWNER-ACCEPTED OFFICIAL MASTER — v3.0.4; REGISTERED IN MAIN VIA PR #94 MERGE** |
| Governing artifact | `docs/architecture/MDG-ARCH-MASTER-001_v3.0.4.txt` |
| Owner-acceptance effective date | 2026-11-24 |
| Registration vehicle | PR #94; merged 2026-11-24T08:57:40Z |
| PR #94 merge commit | `0b28d427e6f3a682224e33eab087127cc303f4b2` |
| Main verification SHA | `ab61b5dd76d0eb18f081af0e42e10c04f3f40749` |
| Governing Master pre-correction blob at verification | `b8d1f4beda966b00c2fdab1cd3781ee3e0eed3ea` |
| Supersedes | v1.3 current-registration status; v1.0–v1.3 remain historical records |

## 1. Current Product Owner directive

On 2026-11-24, the Product Owner explicitly designated **MDG-ARCH-MASTER-001 v3.0.4 as the sole current, accepted, official and governing Architecture/Accounting Master** for all MD-Gsm project work.

v3.0.3, v3.0.1, v3.0, v2.6, v2.5 and earlier versions are historical snapshots/reference records only. Their prior status statements remain evidence of the decisions and sequence at the time, but they do not define current authority.

## 2. Repository registration — COMPLETE

PR #94, titled `docs(architecture): register v3.0.4 as official master`, merged to `main` on 2026-11-24T08:57:40Z at merge commit `0b28d427e6f3a682224e33eab087127cc303f4b2`.

The main commit verified for this record is `ab61b5dd76d0eb18f081af0e42e10c04f3f40749`. Its tree contains both the historical v3.0.3 artifact and the governing v3.0.4 artifact. The v3.0.4 path is `docs/architecture/MDG-ARCH-MASTER-001_v3.0.4.txt`; its Git blob at this verification point, before the controlled v3.0.4 text correction in PR #92, was `b8d1f4beda966b00c2fdab1cd3781ee3e0eed3ea`.

The PR #94 branch name `docs/official-master-v3.0.3-20261124` is a historical branch name only. The PR title, merge commit and merged artifact confirm v3.0.4 registration. The repository status is **MERGED / COMPLETE**, not pending.

## 3. v3.0.4 scope and incorporated Owner decisions

v3.0.4 retains the complete architecture/accounting body derived from v3.0.3 and incorporates the bounded IdentityAccess / Bootstrap / Recovery changes recorded under CHG-101, including the 2026-11-24 clarification of initial Product Owner recovery.

The owner-recovery policy is:
- recovery restores access only to the original immutable Product Owner AccountId and binding;
- no second owner, replacement, transfer or successor can be created;
- the owner can recover by either an owner-defined recovery code chosen in the initial Setup Wizard or an Email OTP sent to the verified owner email;
- customers do not configure SMTP or sender credentials;
- the product uses a centrally managed Google/Gmail sender account owned by MD-Gsm; its account and authorization are provisioned during final release preparation, not customer installation;
- sender credentials/tokens must not be embedded in distributed binaries, source control or store databases; the final central sending component, secure transport, OAuth/token custody, abuse controls and operational behavior remain design and release gates;
- the owner-defined recovery code remains independent of email-service availability.

This is an Owner-approved product/architecture decision. It does not assert implementation, test PASS, independent review or release readiness.

## 4. Relationship to PR #92

PR #92 is the active O20/O21 and five-package implementation workstream. Its input head contained a byte-identical copy of the v3.0.4 Master registered in main. The current PR #92 change set archives the complete pre-change v3.0.4 file and updates that same file path in place; it does not create a new Master version or reopen PR #94.

The baseline-registration v1.4 and project-authority-control v1.1 successors are supporting corrections carried in PR #92. Until PR #92 merges, main may still contain the prior v1.3/v1.0 support records with stale "merge pending" text; those support-record statements do not undo or supersede the already merged v3.0.4 Master.

## 5. Authority boundaries

- v3.0.4 is the sole current Master. No subordinate document, PR description, workpaper, earlier version or historical status paragraph may designate v3.0.3 as the current Master.
- The Master is changed only in the same `MDG-ARCH-MASTER-001_v3.0.4.txt` file, after a complete untouched backup with timestamp, timezone, reason, original and backup paths, byte length, source Git blob SHA and SHA-256 metadata, as required by §1.7.
- This registration record does not imply implementation completion, independent technical review, test PASS, evidence acceptance, G1, Posting Release, production migration or Go-Live.

## 6. Version history

| Version | Date | Record |
|---|---|---|
| 1.0 | 2026-11-21 | Original registration of v3.0.3 through PR #71. |
| 1.1 | 2026-11-23 | Historical record of bounded v3.0.4 successor direction under CHG-101. |
| 1.2 | 2026-11-24 | Historical reaffirmation of v3.0.3; superseded by the later explicit Owner direction in v1.3. |
| 1.3 | 2026-11-24 | Records v3.0.4 as sole official governing Master; its merge-pending repository status was stale after PR #94 merged. |
| 1.4 | 2026-12-01 | Verifies PR #94 merge and v3.0.4 in main; corrects stale merge-pending status and reconciles PR #92. |

**END — MDG-ARCH-BASELINE-REGISTRATION-001 v1.4**
