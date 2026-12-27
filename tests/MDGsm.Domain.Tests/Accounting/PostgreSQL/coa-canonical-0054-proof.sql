-- Migration 0054 disposable PostgreSQL proof. Run only on a marked MDGSM_DISPOSABLE_TEST_DB.
DO $proof$
DECLARE
    v_accounts integer;
    v_v6 integer;
    v_features integer;
    v_channels integer;
    v_projection integer;
BEGIN
    SELECT count(*) INTO v_accounts FROM accounting.coa_account_registry
     WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL AND account_code<>'110809';
    SELECT count(*) INTO v_v6 FROM accounting.coa_current_account_definitions
     WHERE definition_version=6 AND account_status='ACTIVE'
       AND posting_eligibility='BLOCKED' AND postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE;
    SELECT count(*) INTO v_features FROM accounting.coa_current_account_canonical_features f
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=f.account_code AND d.definition_version=f.definition_version;
    SELECT count(*) INTO v_channels FROM accounting.coa_account_channel_dispositions
     WHERE definition_version=6 AND disposition='BLOCKED';
    SELECT count(*) INTO v_projection FROM accounting.coa_current_account_canonical_completion;

    IF v_accounts<>81 OR v_v6<>81 OR v_features<>972 OR v_channels<>162 OR v_projection<>81 THEN
        RAISE EXCEPTION '0054 proof counts mismatch: accounts %, v6 %, features %, channels %, projection %.',
            v_accounts,v_v6,v_features,v_channels,v_projection;
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.coa_current_account_canonical_completion
                WHERE jsonb_array_length(feature_evidence)<>12
                   OR manual_journal_disposition<>'BLOCKED'
                   OR automatic_posting_disposition<>'BLOCKED'
                   OR posting_eligibility<>'BLOCKED'
                   OR postable IS TRUE OR direct_posting_allowed IS TRUE) THEN
        RAISE EXCEPTION '0054 proof found a non-fail-closed account/channel.';
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.coa_current_account_canonical_completion
                WHERE opening_balance_disposition='ALLOW'
                   AND NOT EXISTS (
                       SELECT 1 FROM accounting.opening_balance_account_eligibility e
                        WHERE e.account_code=coa_current_account_canonical_completion.account_code
                          AND e.account_definition_version=coa_current_account_canonical_completion.definition_version
                          AND e.disposition='ALLOW')) THEN
        RAISE EXCEPTION 'Opening Balance projection returned ALLOW without an exact-current-version Migration 0050 row.';
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.coa_account_canonical_feature_evidence
                WHERE account_code='110701' AND definition_version=6
                  AND feature_name IN ('Nature','NormalBalance')
                  AND feature_status='VERIFIED') THEN
        RAISE EXCEPTION 'Conflicted 110701 was incorrectly assigned Nature or NormalBalance.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM accounting.coa_current_account_canonical_completion
                    WHERE account_code='5106'
                      AND nature='Expense' AND normal_balance='DEBIT'
                      AND canonical_status='DESIGN_ONLY'
                      AND release_scope='UNASSIGNED'
                      AND effective_from IS NULL
                      AND postable IS FALSE AND direct_posting_allowed IS FALSE) THEN
        RAISE EXCEPTION '5106 Expense/Debit design-only evidence or Posting blocks were not preserved.';
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.coa_current_account_canonical_completion WHERE account_code='110809')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_registry WHERE account_code='2115') THEN
        RAISE EXCEPTION 'Prohibited or unapproved account identifier was introduced.';
    END IF;
END;
$proof$;

-- Append-only proof: UPDATE, DELETE and TRUNCATE must all fail with SQLSTATE 55000.
DO $immutability$
DECLARE
    v_code varchar(6);
BEGIN
    SELECT account_code INTO v_code
      FROM accounting.coa_account_channel_dispositions
     WHERE definition_version=6 AND channel='MANUAL_JOURNAL'
     ORDER BY account_code LIMIT 1;

    BEGIN
        UPDATE accounting.coa_account_channel_dispositions
           SET rationale='tamper'
         WHERE account_code=v_code AND definition_version=6 AND channel='MANUAL_JOURNAL';
        RAISE EXCEPTION '0054 immutability failure: UPDATE unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    BEGIN
        DELETE FROM accounting.coa_account_channel_dispositions
         WHERE account_code=v_code AND definition_version=6 AND channel='MANUAL_JOURNAL';
        RAISE EXCEPTION '0054 immutability failure: DELETE unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    BEGIN
        EXECUTE 'TRUNCATE accounting.coa_account_channel_dispositions';
        RAISE EXCEPTION '0054 immutability failure: TRUNCATE unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
END;
$immutability$;

SELECT 'PASS: Migration 0054 81-account version 6, 972 feature evidence rows, 162 blocked channel dispositions, exact-version Opening Balance projection, 5106 design-only preservation and append-only guards.' AS result;
