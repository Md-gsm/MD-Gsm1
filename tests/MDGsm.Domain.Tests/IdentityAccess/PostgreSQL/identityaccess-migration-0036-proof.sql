-- Safe only on the marked disposable PostgreSQL database after all application migrations.
DO $guard$
BEGIN
 IF COALESCE((SELECT pg_catalog.shobj_description(oid,'pg_database')
   FROM pg_catalog.pg_database WHERE datname=current_database()),'')
   NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
   RAISE EXCEPTION 'Refusing SMS recovery proof on an unmarked database';
 END IF;
END;
$guard$;
DO $proof$
DECLARE
 v_definition text;
 v_email_rows bigint;
BEGIN
 SELECT pg_catalog.pg_get_constraintdef(oid) INTO v_definition
 FROM pg_catalog.pg_constraint
 WHERE conrelid='identity.recovery_challenges'::regclass
   AND conname='ck_identity_recovery_challenges_channel' AND contype='c';
 IF v_definition IS NULL OR v_definition NOT LIKE '%sms%' OR v_definition LIKE '%email%' THEN
  RAISE EXCEPTION '0036 assertion 1: recovery channel constraint is not SMS-only: %',v_definition;
 END IF;
 SELECT count(*) INTO v_email_rows FROM identity.recovery_challenges WHERE channel='email';
 IF v_email_rows <> 0 THEN
  RAISE EXCEPTION '0036 assertion 2: legacy email recovery challenge rows remain';
 END IF;
END;
$proof$;
