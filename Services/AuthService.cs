using Microsoft.Extensions.Configuration;
using Microsoft.JSInterop;

namespace FuelLens.Services;

public sealed class AuthService(IConfiguration configuration, IJSRuntime js)
{
    public string Url => (configuration["Supabase:Url"] ?? "").TrimEnd('/');
    public string Key => configuration["Supabase:PublishableKey"] ?? "";
    public bool Configured => Uri.TryCreate(Url, UriKind.Absolute, out var uri) && uri.Scheme == "https" && Key.Length > 0;
    public bool DemoEnabled => string.Equals(configuration["DemoEnabled"], "true", StringComparison.OrdinalIgnoreCase);

    public ValueTask<string?> InitializeAsync() => Configured
        ? js.InvokeAsync<string?>("fuel.auth.init", Url, Key)
        : ValueTask.FromResult<string?>(null);

    public ValueTask SignInAsync() => js.InvokeVoidAsync("fuel.auth.signIn");
    public ValueTask<string?> TokenAsync(bool force = false) => js.InvokeAsync<string?>("fuel.auth.token", force);
    public ValueTask SignOutAsync() => js.InvokeVoidAsync("fuel.auth.signOut");
}
