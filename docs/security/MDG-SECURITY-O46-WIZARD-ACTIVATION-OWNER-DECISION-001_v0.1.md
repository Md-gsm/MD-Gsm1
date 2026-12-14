# O-46 Wizard Activation and Security Profile Owner Decision

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-O46-WIZARD-ACTIVATION-OWNER-DECISION-001 |
| Version / Date | 0.1 / 2026-12-10 |
| Status | **PRODUCT OWNER DECISION — LOCAL WIZARD ACTIVATION AUTHORIZED WITH EXPLICIT SOFTWARE ASSURANCE** |
| Repository | `Md-gsm/MD-Gsm1` |
| Supersedes | The 2026-12-08 instruction that kept `EnablePipe=false` and `ShowWizard=false` until physical PCP/CNG/TPM proof. |

## 1. Owner decision

The Product Owner removes physical execution of the Microsoft Platform Crypto Provider (PCP) / TPM path on a designated TPM-ready host as a prerequisite to opening or completing the local first-run Owner Wizard.

The accepted dependency is now:

`Central Server Setup → Journal and validated security profile → local Named Pipe → first-run Wizard → OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated → Completed`

The physical PCP/TPM proof is a separate hardware qualification track. It must not be used as a gate that prevents the user from entering or progressing through the local first-run Wizard when the approved Software KSP profile is available.

## 2. Fresh-install protection selection

1. A genuinely new installation proposes `SOFTWARE_KSP_ROLLBACKABLE` irrespective of whether Windows reports a present/ready TPM. TPM presence alone is not evidence that PCP keys, their persisted DACL, service-SID operations or the TPM NV counter are qualified.
2. Setup must create the installation-scoped, non-exportable machine keys using Microsoft Software Key Storage Provider, apply and verify the protected SYSTEM + exact `NT SERVICE\\MDGsmApi` DACL, create the DPAPI LocalMachine-protected monotonic counter, publish the DPAPI-protected profile last, and validate exact readback.
3. The profile must declare `HardwareBacked=false`, `HardwareAntiRollback=false`, and `SoftwareProtectedRollbackable`. The user-facing Wizard must explain that restoring an old disk snapshot can roll back this software counter. It must never label this profile TPM-backed or hardware anti-rollback.
4. Existing immutable profile choices always win. Setup must not silently downgrade an existing Hardware profile to Software, or upgrade a Software profile to Hardware. A future profile migration requires a separate explicit Owner decision, migration design and preservation proof.

This is a deterministic Software KSP selection policy for fresh installs while PCP/TPM qualification remains open; it is not a catch-all fallback after an unknown hardware error.

## 3. Activation boundary

After the selected profile has passed LocalSystem provisioning and exact readback, the one Central Server Setup is authorized to:

- set `IdentityAccess:O46Bootstrap:EnablePipe=true`;
- set `IdentityAccess:O46Bootstrap:ShowWizard=true`;
- bind `AuthorizedOperatorSid` to the exact original elevated Setup identity already recorded in protected PostgreSQL provisioning state;
- write the same InstallationId and validated profile identifier to the Desktop's non-secret settings;
- launch the Desktop Wizard automatically at successful Setup completion under the original interactive user's token.

The Pipe remains a local Windows Named Pipe with remote clients rejected, exact server/service identity validation and an ACL restricted to the recorded Setup operator. It is not a DBA maintenance channel and never carries cluster-administrator credentials.

The API's business/LAN routes and client connection bundle must remain closed until the exact durable Owner, Organization and FiscalPeriod receipts exist for the same InstallationId and SetupOperationId and the completion rules independently accept them.

## 4. Wizard progression

The local Wizard must display:

1. automatic key/profile preparation and the actual assurance level;
2. first Product Owner registration;
3. Organization setup;
4. initial Persian-calendar FiscalPeriod setup;
5. the overall completion state.

After a committed OwnerBound receipt, the same Wizard must remain available and show Organization and FiscalPeriod as the next steps. It must not close and imply that the entire first-run setup is complete merely because OwnerBound succeeded.

The current Organization and Accounting implementation slices are not yet sufficient to create business records. Until their module-owned contracts, required user inputs, persistence adapters and migration authorization are complete, those stages remain visibly pending. The Wizard must not invent Organization, Branch, Warehouse, fiscal dates, period labels/codes or statuses, and it must not write business data through Platform or IdentityAccess.

## 5. Database and migration boundary

This decision authorizes only the already-defined, fixed O-46 local Owner Wizard/Named Pipe path using the accepted O-46 database capabilities from the merged database work package, when those capabilities are present and validated.

It does not authorize:

- arbitrary SQL, a generic bootstrap dispatcher or a new PostgreSQL principal;
- bypassing the separate signed Maintenance/package trust boundary;
- applying unauthorized production migrations or broadening runtime database grants;
- creating Organization/FiscalPeriod records before their respective module contracts and migration gates are accepted;
- opening a network listener, client registration, G1, O-46 Runtime beyond this local one-time bootstrap, production release or Go-Live.

If an approved database routine, credential or receipt is unavailable, the Wizard must show a sanitized blocked state and fail closed. It must not claim OwnerBound.

## 6. PCP/TPM qualification remains active, but is no longer a Wizard prerequisite

The following hardware work remains required before a future installation may select the Hardware PCP/TPM profile:

- disposable PCP key creation and persisted protected-DACL readback;
- positive Sign/Decrypt and negative DACL/owner/export/delete operations under the actual MDGsmApi Service SID;
- TPM NV counter binding and authorization-custody proof;
- repair, restore, interruption, TPM-replacement and exact independent review.

These proofs may be performed after the local Wizard is active. No production PCP key or TPM NV provisioning is permitted merely because the Wizard is open.

## 7. Required exact-head evidence

- Software KSP provisioning and actual LocalService / `NT SERVICE\\MDGsmApi` positive/negative key-use evidence;
- installer-created protected profile, exact operator SID and same InstallationId;
- active local Named Pipe and Desktop Wizard auto-launch;
- loopback-only network state until all module receipts complete;
- replay, duplicate Owner, service restart, Repair and reinstall preservation;
- exact-head Windows Installer, PostgreSQL, Persons and CodeQL workflows;
- independent review and Product Owner acceptance on the final SHA.

This decision does not waive independent review or authorize production Go-Live.

**END — O-46 Wizard Activation and Security Profile Owner Decision v0.1**
