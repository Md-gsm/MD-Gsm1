using System.Net.Http.Headers;
using System.Net.Mail;
using System.Text;
using System.Text.Json;
using MDGsm.IdentityAccess.Application;
using Microsoft.Extensions.Configuration;

namespace MDGsm.Infrastructure.IdentityAccess;

/// <summary>
/// Sends owner recovery messages through the central software-owned Gmail
/// account using its narrowly-scoped Google OAuth refresh-token configuration.
/// Credentials are read only from central service configuration; there are no
/// customer SMTP fields, passwords, sender addresses or mail-routing options.
/// </summary>
public sealed class GoogleGmailRecoveryEmailSender(
    HttpClient httpClient,
    IConfiguration configuration) : IRecoveryEmailSender
{
    private const string TokenEndpoint = "https://oauth2.googleapis.com/token";
    private const string GmailSendEndpoint = "https://gmail.googleapis.com/gmail/v1/users/me/messages/send";

    private readonly string? _clientId = configuration["IdentityAccess:RecoveryEmail:Google:OAuthClientId"];
    private readonly string? _clientSecret = configuration["IdentityAccess:RecoveryEmail:Google:OAuthClientSecret"];
    private readonly string? _refreshToken = configuration["IdentityAccess:RecoveryEmail:Google:RefreshToken"];
    private readonly string? _senderAddress = configuration["IdentityAccess:RecoveryEmail:Google:SenderAddress"];

    public bool IsAvailable =>
        !string.IsNullOrWhiteSpace(_clientId) &&
        !string.IsNullOrWhiteSpace(_clientSecret) &&
        !string.IsNullOrWhiteSpace(_refreshToken) &&
        IsMailbox(_senderAddress);

    public async Task SendOwnerRecoveryCodeAsync(
        string recipientEmail,
        string oneTimeCode,
        DateTimeOffset expiresAtUtc,
        CancellationToken cancellationToken)
    {
        if (!IsAvailable)
            throw new InvalidOperationException("The central owner recovery email service is not configured.");

        if (!IsMailbox(recipientEmail) || !IsRecoveryCode(oneTimeCode) ||
            expiresAtUtc <= DateTimeOffset.UtcNow)
            throw new ArgumentException("The owner recovery email payload is invalid.");

        var accessToken = await RefreshAccessTokenAsync(cancellationToken);
        var rawMessage = BuildRawMessage(_senderAddress!, recipientEmail, oneTimeCode, expiresAtUtc);

        using var request = new HttpRequestMessage(HttpMethod.Post, GmailSendEndpoint);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
        request.Content = new StringContent(
            JsonSerializer.Serialize(new { raw = Base64UrlEncode(Encoding.UTF8.GetBytes(rawMessage)) }),
            Encoding.UTF8,
            "application/json");

        using var response = await httpClient.SendAsync(request, cancellationToken);
        if (!response.IsSuccessStatusCode)
        {
            // Response bodies are deliberately not included; Google's body may
            // contain request metadata and must never leak into application logs.
            throw new HttpRequestException(
                $"The central owner recovery email service returned HTTP {(int)response.StatusCode}.");
        }
    }

    private async Task<string> RefreshAccessTokenAsync(CancellationToken cancellationToken)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, TokenEndpoint)
        {
            Content = new FormUrlEncodedContent(new Dictionary<string, string>
            {
                ["client_id"] = _clientId!,
                ["client_secret"] = _clientSecret!,
                ["refresh_token"] = _refreshToken!,
                ["grant_type"] = "refresh_token"
            })
        };

        using var response = await httpClient.SendAsync(request, cancellationToken);
        if (!response.IsSuccessStatusCode)
            throw new HttpRequestException(
                $"The central owner recovery OAuth token endpoint returned HTTP {(int)response.StatusCode}.");

        await using var body = await response.Content.ReadAsStreamAsync(cancellationToken);
        using var document = await JsonDocument.ParseAsync(body, cancellationToken: cancellationToken);
        if (!document.RootElement.TryGetProperty("access_token", out var accessTokenElement) ||
            accessTokenElement.ValueKind != JsonValueKind.String)
            throw new InvalidDataException("The central owner recovery OAuth response omitted its access token.");

        var token = accessTokenElement.GetString();
        return !string.IsNullOrWhiteSpace(token)
            ? token
            : throw new InvalidDataException("The central owner recovery OAuth response contained an empty access token.");
    }

    private static string BuildRawMessage(
        string sender,
        string recipient,
        string code,
        DateTimeOffset expiresAtUtc)
    {
        var subject = Convert.ToBase64String(Encoding.UTF8.GetBytes("MD-Gsm owner password recovery"));
        var body = string.Join("\r\n",
            "A password recovery was requested for the Product Owner account bound to this installation.",
            "",
            $"One-time recovery code: {code}",
            $"Expires at (UTC): {expiresAtUtc.ToUniversalTime():yyyy-MM-dd HH:mm:ss 'UTC'}",
            "",
            "This code can be used once. If you did not request this message, ignore it.");

        return string.Join("\r\n",
            $"From: {sender}",
            $"To: {recipient}",
            $"Subject: =?UTF-8?B?{subject}?=",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64",
            "",
            Convert.ToBase64String(Encoding.UTF8.GetBytes(body)));
    }

    private static bool IsMailbox(string? value)
    {
        if (string.IsNullOrWhiteSpace(value) || value.Length > 320 ||
            value.Contains('\r') || value.Contains('\n'))
            return false;

        try
        {
            return string.Equals(
                new MailAddress(value).Address,
                value,
                StringComparison.OrdinalIgnoreCase);
        }
        catch (FormatException)
        {
            return false;
        }
    }

    private static bool IsRecoveryCode(string value)
    {
        if (value.Length != 43) return false;
        return value.All(character =>
            character is >= 'A' and <= 'Z' or >= 'a' and <= 'z' or
                >= '0' and <= '9' or '-' or '_');
    }

    private static string Base64UrlEncode(ReadOnlySpan<byte> value) =>
        Convert.ToBase64String(value).TrimEnd('=').Replace('+', '-').Replace('/', '_');
}
