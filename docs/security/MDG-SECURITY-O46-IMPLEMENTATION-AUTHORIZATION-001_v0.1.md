# O-46 Initial Product Owner Bootstrap — Implementation Authorization Record

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-IMPLEMENTATION-AUTHORIZATION-001 |
| Version / date | 0.1 / 2026-12-04 |
| Authority | Product Owner |
| Delivery scope | PR #92 — `security/o20-o21-final-closure` |
| Status | **OWNER AUTHORIZED — SOURCE IMPLEMENTATION AND DISPOSABLE VERIFICATION; RELEASE GATES OPEN** |

## 1. Explicit Product Owner authorization

On 2026-12-04, the Product Owner explicitly authorized completing **all technical prerequisites** for O-46 Initial Product Owner Bootstrap and continuing implementation through final technical completion.

This authorization supersedes earlier O-46 document statements that implementation/source work was not yet authorized, but only within the implementation and disposable-verification scope below. It does not silently supersede the separate production, release, or independent-review gates.

## 2. Authorized work

The implementation team may proceed within PR #92 to:

1. Complete the local Wizard-to-Named-Pipe client/server path, strict framing, exact Windows token binding, Dispatcher and Coordinator composition.
2. Complete PREPARED Journal recovery, exact retry/unknown-commit handling, and Windows CNG/TPM adapter integration.
3. Author the already-reserved IdentityAccess SQL objects within the exact reserved scope for Migration 0010 and the exact two fixed-signature O-46 routines associated with reservation 0017, after resolving their execution-channel compatibility with the DbMigrator and maintenance-package contracts.
4. Execute PostgreSQL 18 disposable tests on Linux and Windows, including schema/ACL/catalog checks, concurrent issue/claim, replay, expiry, rollback, unknown commit and exact recovery behavior.
5. Implement a fixed, local-only maintenance/provisioning package for the two already-approved bootstrap principals and existing TPM/CNG prerequisites, without creating any additional PostgreSQL principal.
6. Add adversarial tests, secret-sentinel checks, controlled evidence and exact-SHA CI validation.

## 3. Immutable security boundaries

The following limits remain binding:

- Exactly two new PostgreSQL principals: `mdgsm_identity_bootstrap_fn_owner` and `mdgsm_bootstrap_executor`.
- No third role, LOGIN, membership edge, worker identity, reader identity or database credential.
- Exactly two fixed-signature SECURITY DEFINER routines: Issue and Claim. No generic SQL dispatcher and no third reconciliation routine.
- The executor remains NOLOGIN until its separate activation gate is explicitly satisfied; it receives no direct table/column/sequence privileges.
- No cluster-superuser credential enters the Wizard, Setup Service, API, Desktop client, DbMigrator, process arguments, environment variables, repository, logs or evidence.
- The Windows Named Pipe is only the local Setup channel. It never performs DDL or maintenance provisioning.
- The initial Product Owner binding is immutable and installation-bound. No replacement, transfer, second owner or reset path may create a new binding.
- The Journal remains protected by the approved CNG/TPM design; no DPAPI or software-key fallback is permitted.

## 4. Explicit non-authorization

This record does **not** authorize:

- Applying any migration or DDL to a live/production database.
- Creating production roles, LOGINs, memberships, grants, passwords, API credentials or executor secrets.
- Enabling the executor LOGIN or production Named Pipe activation on a deployed server.
- Creating a real Product Owner account or binding outside a controlled, separately approved deployment operation.
- Enabling IdentityAccess G1, general Runtime, Recovery, Gate D, release, posting, or Go-Live.
- Waiving PostgreSQL 18 adversarial tests, Windows TPM/CNG hardware evidence, secret-sentinel checks, independent Security/Architecture review, or exact-head CI.

Any implementation that cannot satisfy the fixed two-principal boundary or the exact two-routine boundary must stop and return a concrete conflict; it must not invent a privilege or identity workaround.

## 5. Acceptance rule

O-46 may be reported technically complete only when all in-scope source code is integrated, PostgreSQL 18 disposable proofs pass on Linux and Windows, Windows Journal/CNG/TPM tests pass or are explicitly bounded by a documented hardware limitation, secret-sentinel checks pass, and the independent reviewer accepts the exact final source SHA and evidence.

PR #92 remains OPEN / DRAFT / UNMERGED until all five PR packages and their integrated gates are complete. This authorization is not a merge approval.

**END — O-46 Implementation Authorization Record v0.1**
