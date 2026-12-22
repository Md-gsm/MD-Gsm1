-- Recovery channel is SMS-only from this migration forward.
-- Historical email challenge rows are ephemeral recovery material and are
-- removed before narrowing the channel constraint; audit evidence is retained.
UPDATE identity.recovery_challenges
   SET revoked_at_utc = COALESCE(revoked_at_utc, clock_timestamp())
 WHERE channel = 'email'
   AND consumed_at_utc IS NULL;

DELETE FROM identity.recovery_challenges
 WHERE channel = 'email';

ALTER TABLE identity.recovery_challenges
    DROP CONSTRAINT ck_identity_recovery_challenges_channel;

ALTER TABLE identity.recovery_challenges
    ADD CONSTRAINT ck_identity_recovery_challenges_channel
    CHECK (channel = 'sms');

COMMENT ON TABLE identity.recovery_challenges IS
    'Short-lived, one-time SMS OTP challenges for the immutable Product Owner. Email recovery challenges are not supported.';
