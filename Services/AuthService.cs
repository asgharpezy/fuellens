using System.Text;
using System.Text.RegularExpressions;
using Microsoft.Extensions.Configuration;
using Microsoft.JSInterop;

namespace FuelLens.Services;

public sealed class AuthService(IConfiguration configuration, IJSRuntime js)
{
    private const string AccountDomain = "@users.fuellens.invalid";
    private static readonly Regex UsernamePattern = new(@"\A[a-z0-9][a-z0-9_-]{2,23}\z", RegexOptions.CultureInvariant);

    public string Url => (configuration["Supabase:Url"] ?? "").TrimEnd('/');
    public string Key => configuration["Supabase:PublishableKey"] ?? "";
    public bool Configured => Uri.TryCreate(Url, UriKind.Absolute, out var uri) && uri.Scheme == "https" && Key.Length > 0;
    public bool DemoEnabled => string.Equals(configuration["DemoEnabled"], "true", StringComparison.OrdinalIgnoreCase);

    public ValueTask<string?> InitializeAsync() => Configured
        ? js.InvokeAsync<string?>("fuel.auth.init", Url, Key)
        : ValueTask.FromResult<string?>(null);

    public ValueTask<string> AuthenticateAsync(string username, string password, bool register)
    {
        if (!Configured)
            throw new InvalidOperationException("FuelLens accounts are unavailable until Supabase is configured.");

        var normalized = username.Trim().ToLowerInvariant();
        if (!UsernamePattern.IsMatch(normalized))
            throw new InvalidOperationException("Use 3–24 characters for your username. Start with a letter or number, then use letters, numbers, underscores or hyphens.");

        if (password.Length == 0)
            throw new InvalidOperationException("Enter your password.");
        if ((register && password.Length < 12) || Encoding.UTF8.GetByteCount(password) > 72)
            throw new InvalidOperationException("Use at least 12 characters and no more than 72 bytes for your password.");

        return js.InvokeAsync<string>("fuel.auth.authenticate", normalized + AccountDomain, password, register);
    }

    public ValueTask<string?> TokenAsync(bool force = false) => js.InvokeAsync<string?>("fuel.auth.token", force);
    public ValueTask SignOutAsync() => js.InvokeVoidAsync("fuel.auth.signOut");
}
