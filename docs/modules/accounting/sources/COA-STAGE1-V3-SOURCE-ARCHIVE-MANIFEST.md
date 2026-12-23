# COA Stage 1 v3 — Source archive manifest

Date: 2026-12-23

## Archived source extract

- Repository path: `docs/modules/accounting/sources/MDG-WP06-COA-76-ROW-SOURCE-REGISTER_v0.2-derived.csv.gz`
- The archived extract contains the 76 source-register rows and only the fields required for code identity, titles, parent text, row status and unresolved/open conditions.
- SHA-256 of the extracted UTF-8 CSV bytes: `daf1a9c997506e223e863f232eab9c95512ac4b3ee894e97b7cf0cb24182f684`
- SHA-256 of the compressed repository artifact: `f950c9c7128b95fe54d442887bc5f2f07c8eea2608cda47f025e78ac9fd616b9`

## Original user-provided files and lineage

- Original 76-row source-register file SHA-256: `78c3793c075ff4aaebef4b86230411d3dca52233f0cca3c81278b2f4607acbb1`. The committed extract is derived from this original; it does not claim byte-for-byte identity with it.
- COA v1.5 controlled reconstruction SHA-256: `b21bb4a9999f6b503c9e3c215a3b5db6029d659a17587e8f7359280c9450e3f8`. It is not the recovered original COA master and is not used to auto-populate canonical account attributes in Migration 0037.
- Owner decision proposal SHA-256: `7f90703e9d7738749f0483ceee07de05c696a0bedd257a89b9491064ba43b305`; archived separately as `MDG-ACC-COA-STAGE1-OWNER-DECISIONS-001_v0.1.md`. Its proposed Nature/NormalBalance values remain proposals and are not accepted by Migration 0037.
- Canonical 7C v0.4 and 7B v0.2 sources are existing repository workpapers; their exact Git blob SHA values are recorded in `accounting.coa_decision_evidence`.

The database lineage stores the committed extract SHA, source locator and evidence status. The original-file SHA is retained here to preserve traceability without misrepresenting the derived extract as the original file.
