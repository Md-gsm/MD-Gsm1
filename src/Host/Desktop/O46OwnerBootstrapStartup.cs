using System.IO;
using System.Text.Json;

namespace MDGsm.Desktop;

internal static class O46OwnerBootstrapStartup
{
    public static bool IsWizardModeEnabled()
    {
        var path = Path.Combine(AppContext.BaseDirectory, "appsettings.json");
        if (!File.Exists(path))
            return false;

        using var document = JsonDocument.Parse(File.ReadAllText(path));
        return document.RootElement.TryGetProperty("IdentityAccess", out var identity) &&
            identity.TryGetProperty("O46Bootstrap", out var bootstrap) &&
            bootstrap.TryGetProperty("ShowWizard", out var showWizard) &&
            showWizard.ValueKind == JsonValueKind.True;
    }
}
