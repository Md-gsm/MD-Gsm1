# IdentityAccess and O-20 — Stage 5 Exact-Head Closeout

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-O20-STAGE-05-IMPLEMENTATION-RECORD-001 |
| Version / Date | 0.3 / 2026-12-02 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | `security/o20-o21-final-closure` |
| Supersedes | v0.2 only for exact-head verification/evidence; v0.1 and v0.2 remain historical |
| Implementation source baseline | `f9cf0cb4f67cab8bf0fd0f98832e9d9c4d27a121` |
| Current exact-head verification | `9f6cc25c52bc9dca16979f46c68eed22ddb228aa` |
| Status | SOURCE IMPLEMENTATION COMPLETE; EXACT-HEAD RELEASE / CHECKSUM / LINUX & WINDOWS POSTGRESQL 18 / O-20 / CODEQL WORKFLOW PASS; INDEPENDENT REVIEW AND PRODUCTION GATES OPEN |
| Authority | Architecture Master v3.0.4; IdentityAccess Permission Matrix v2.0; IA-G1 Reconciliation Register v1.7; PR #92 Scope v1.3 |

## 1. Scope and source reconciliation

Stage 5 covers IdentityAccess authorization/session implementation and the bounded O-20 role, privilege and worker-isolation controls required by PR #92.

The source/test tree verified on `ee7354ec2b16b88e2504b4c47543289e656c7d83` is unchanged through current HEAD `9f6cc25c52bc9dca16979f46c68eed22ddb228aa`. GitHub compare reports only the v0.2 evidence-record and manifest changes between those heads; no source, test, SQL or workflow file changed. CI was rerun on current HEAD.

The full implementation description remains in v0.2 §§2–4. This successor updates exact-head evidence and status only.

## 2. Implementation disposition

**IdentityAccess source implementation is present:**
- Public Contract v1.2; validated request principal from server-established session claims; exact permission checks; transaction-scoped revalidation and fail-closed persistence/session behavior.
- PostgreSQL-backed login/session lifecycle, opaque token-digest persistence, credential-version/revocation checks, lockout, inactivity/absolute lifetime, forced password change and sensitive Persons authorization.
- 63 approved permission keys and 42 R1 resource/relationship families mapped. The six IdentityAccess source resolvers (Account, Session, recovery, Role assignment, Permission policy/grants and Session policy) require the caller's exact PostgreSQL transaction and do not disclose secrets/digests.
- The stale-credential/disabled-Account session-capacity correction and PostgreSQL regression tests are included.

**O-20 controls and proof assets are present:**
- `mdgsm_runtime` NOLOGIN least-privilege ACL; separate `migration_runner` LOGIN/NOINHERIT with one SET-only edge to `mdgsm_schema_owner`.
- O-20-G fail-closed catalog assertions and run-specific inventory cover role attributes, membership, ownership, effective privileges, default ACL and PUBLIC access.
- Linux PostgreSQL 18 exercises O-20-D isolated backup/restore, O-20-G inventory and assertions, temporary runtime LOGIN positive/negative checks and the explicit O-20 proof set.
- Windows PostgreSQL 18.6 runs O-20-G assertions/inventory, runtime grant checks, IdentityAccess PostgreSQL integration and disposable support-identity, emergency, runtime LOGIN mapping and worker least-privilege proofs.
- Worker tests separate immutable event payload from mutable delivery metadata.

All such PostgreSQL evidence is from marked disposable CI databases. No production role, LOGIN, membership, grant, credential or worker was provisioned.

## 3. Exact-head technical verification — 2026-12-02

All rows are tied to PR #92 HEAD `9f6cc25c52bc9dca16979f46c68eed22ddb228aa`.

| Evidence | Run / Job | Result |
|---|---|---|
| Release build and all non-Integration tests | Persons Module Gates `46936336580` / `143658901839` | PASS |
| Specification, permission catalogue, Resource Registry and checksum verification | `46936336580` / `143658901648` | PASS |
| Linux PostgreSQL 18.6, IdentityAccess Integration and O-20 proof set | `46936336580` / `143658901213` | PASS |
| Windows PostgreSQL 18.6, IdentityAccess Integration and O-20 proof set | `46936336580` / `143658901794` | PASS |
| Persons workflow evidence aggregation (13 jobs) | `46936336580` / `143669012499` | PASS |
| CodeQL C# build and analysis workflow | `46936336533` / `143658899861` | PASS |
| Project Charter Owner Gate | `46936336507` / `143658899642` | PASS |
| Windows Installer + API Service Integration | `46936336610` / `143658900627` | PASS |

Additional PostgreSQL proof: migration runner applied the registered migrations on first execution and zero additional migrations on the second; the effective owner was `mdgsm_schema_owner`, and the LOGIN was `migration_runner`. Linux and Windows O-20-G catalog proofs passed; Linux O-20-D backup/restore and temporary runtime LOGIN tests passed; IdentityAccess PostgreSQL tests passed for six resolver families, exact-transaction mismatch, stale/revoked/disabled sessions, credential version, lockout, heartbeat, inactivity/absolute lifetime, session capacity and live permission revalidation. Linux F-03 HTTP login proof confirmed audit/session writes with `session_user=current_user=runtime_app`.

Evidence: [Persons Module Gates](https://github.com/Md-gsm/MD-Gsm1/actions/runs/46936336580) · [CodeQL](https://github.com/Md-gsm/MD-Gsm1/actions/runs/46936336533) · [Project Charter Gate](https://github.com/Md-gsm/MD-Gsm1/actions/runs/46936336507) · [Windows Installer/API](https://github.com/Md-gsm/MD-Gsm1/actions/runs/46936336610) · [PR #92](https://github.com/Md-gsm/MD-Gsm1/pull/92)

The separate GitHub Advanced Security `CodeQL` check-run was still queued at evidence capture; the CodeQL C# GitHub Actions workflow itself completed successfully. No claim is made that the queued check-run completed.

## 4. Explicit non-authorizations and open gates

- All 42 IA-G3 R1 entries remain `runtimeEligible=false`; only `persons.party` is currently permission-enabled. No new `organization.*` key or role grant is added.
- Product Owner protected binding remains `Unavailable`; no inference from username, `super_admin`, email or external identity.
- Migration 0010 and 0017 remain reserved / SQL not authorized. No bootstrap routines or production IdentityAccess schema changes are included.
- Production Runtime LOGIN, memberships, grants, secrets, reporting/emergency identities and audit-delivery worker remain unprovisioned or separately gated.
- O-20-G disposable inventory is not production catalog acceptance. Actual target catalog/identity and independent Security/Platform review remain required.
- IA-G1 Runtime/Go-Live remain unauthorized (`g1Authorized=false`). Independent exact-head Security/Architecture review is still required; the earlier review applies only to its prior SHA.

## 5. Acceptance conclusion

**Stage 5 source implementation and disposable technical verification are complete.** The current exact PR head passed Release build/non-Integration tests, checksum/specification validation, Linux and Windows PostgreSQL 18.6, workflow evidence aggregation, the CodeQL C# workflow, Project Charter Owner Gate and Windows Installer + API Service Integration.

This technical closeout does not close IA-G1, grant O-20 production acceptance, replace independent exact-head review or authorize production Runtime/Go-Live. PR #92 remains Draft/open/unmerged.

**END — IdentityAccess and O-20 Stage 5 Exact-Head Closeout v0.3**
