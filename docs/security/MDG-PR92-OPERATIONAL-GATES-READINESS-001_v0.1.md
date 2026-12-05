# MDG-PR92-OPERATIONAL-GATES-READINESS-001
## PR #92 — Operational gate checklist

| Field | Value |
|---|---|
| Version | 0.1 |
| Prepared | 2026-12-02 |
| Reviewed baseline SHA | f3785e76508ccb38189abdc64900ad791fed715e |
| Status | PREPARED; operational acceptance OPEN |
| G1 / Runtime | NOT GRANTED |

## Boundary

This checklist prepares gates only. It is not owner approval, independent review, production acceptance, G1, Runtime, or Go-Live authorization. No production SQL/DDL, migration apply, seed, grant, LOGIN/role, credential, worker identity, deployment, or Runtime change is authorized.

## Current baseline

- PR #92 is OPEN / DRAFT / UNMERGED.
- On baseline SHA `f3785e76508ccb38189abdc64900ad791fed715e`, Project Charter, CodeQL, Windows Installer/API integration, and Persons Module Gates succeeded; Persons reported 17/17 successful jobs.
- `mrdeljoe4` review is DISMISSED, not approved.
- 42 R1 families remain `runtimeEligible=false`; only `persons.party` is Permission-enabled/mapped and it too remains runtime-ineligible.
- Product Owner secure binding is `Unavailable`.
- O-20 production acceptance and actual production catalog/effective-privilege verification remain OPEN.
- The registry currently has one mapped source resource; remaining R1 families require authoritative source contracts and accepted resolvers.

## Gates and required evidence

### OP-01 — Exact-head evidence
Final SHA; required workflows/jobs all successful on that SHA; tracked-file checksum manifest matches; evidence artifacts identify the same SHA.
Status: baseline PASS; new document commit requires fresh CI.

### OP-02 — R1 catalog
Enumerate all 42 families; record owner, source, persistence, resolver, permission, scope/record predicate, audit policy and tests; validate fail-closed behavior; keep every unaccepted family disabled.
Status: OPEN — one mapped family; remaining families not operationally accepted.

### OP-03 — Product Owner secure binding
Verify approved owner identity/bootstrap; test absent/invalid/expired/revoked cases fail closed; store no secret in Git or CI; record only non-secret evidence.
Status: OPEN — binding Unavailable.

### OP-04 — O-20 production ACL/catalog
Owner-approved production role/object matrix; least-privilege identities; read-only actual catalog and effective-privilege digest; review LOGINs, memberships, grants, ownership, PUBLIC, SECURITY DEFINER and elevated privileges; compare with accepted baseline; document remediation/rollback.
Status: OPEN — disposable PostgreSQL is not production evidence.

### OP-05 — Independent Security/Architecture
`mrdeljoe4` reviews final exact SHA; explicit APPROVED review; no unresolved blocking findings; evidence and review tied to that SHA.
Status: OPEN — prior review dismissed; no current approval.

### OP-06 — Owner G1/Runtime authorization
OP-01 through OP-05 accepted; all relevant source owners accept; Product Owner explicitly authorizes exact SHA, environment, resource/permission set, rollout and rollback. Enable only the authorized set; verify the rest remain disabled.
Status: NOT GRANTED.

### OP-07 — Production rollout/recovery
Approved window/operator; tested backup/restore and rollback; monitoring for health, denial, resolver unavailable, audit ACK and privilege drift; canary/stop conditions; post-deployment smoke tests; signed exact-SHA acceptance.
Status: OPEN — no Go-Live acceptance.

## Stop conditions

Stop if SHA/evidence mismatch, any required CI failure, catalog drift, owner binding unavailable, missing source/resolver/predicate, absent/stale/dismissed review, unresolved blocker, unauthorized SQL/DDL/grant/identity/seed/runtime change, or missing restore/monitoring/rollback evidence.

## Disposition

This checklist closes no operational gate. Keep PR #92 Draft and unmerged; keep all 42 R1 families runtime-ineligible until individually accepted and explicitly authorized.
