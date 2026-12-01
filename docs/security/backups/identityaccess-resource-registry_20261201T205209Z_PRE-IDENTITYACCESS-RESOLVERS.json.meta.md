# Backup metadata

- Source: docs/security/identityaccess-resource-registry.json
- Source ref: security/o20-o21-final-closure
- Source blob SHA-1: b60ef06ca23cae1a88d2b62ad9b85a7df7631248
- Source commit: 6624b4917d2cd242796489509230540ef1b7ee10
- Created: 2026-12-01T20:52:09.504Z
- Reason: Preserve the full pre-change IA-G3 registry before adding read-only source evidence for Account, Session, Recovery, RoleAssignment, PermissionPolicy and SessionPolicy.
- Boundary: Exact copy of the pre-change registry. The new implementation has no host registration, Permission grant, seed, product migration, database role, G1, Runtime, merge or Go-Live authorization.
