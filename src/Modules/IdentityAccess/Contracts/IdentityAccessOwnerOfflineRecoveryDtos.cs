namespace MDGsm.IdentityAccess.Contracts;

public sealed record OwnerOfflineRecoveryKeyStatusResponse(bool Registered);
public sealed record OwnerOfflineRecoveryKeyEnrollmentRequest(string RecoveryKey);
public sealed record OwnerSupportRecoveryRequestInput(string Username);
public sealed record OwnerSupportRecoveryRequestResponse(string Request, DateTimeOffset ExpiresAtUtc);
public sealed record CompleteOfflineOwnerRecoveryRequest(string Username, string Proof, string NewPassword);
