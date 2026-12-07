using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using FuelLens.Models;

namespace FuelLens.Services;

public sealed class ApiException(HttpStatusCode status, string message) : Exception(message)
{
    public bool AccessDenied => status is HttpStatusCode.Unauthorized or HttpStatusCode.Forbidden;
}

public sealed class SupabaseService(HttpClient http, AuthService auth)
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web)
    {
        PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower
    };

    public Task<Profile?> ProfileAsync() => Rpc<Profile>("access_profile");
    public async Task<Snapshot> SnapshotAsync() => await Rpc<Snapshot>("read_snapshot") ?? Snapshot.Empty;
    public Task SaveEntryAsync(PendingEntry entry) => Rpc<object>("save_entry", new { p_operation = entry.OperationId, p_log = entry.Log, p_fuel = entry.Fuel });
    public Task DeleteEntryAsync(Guid logId, DateTimeOffset? version) => Rpc<object>("delete_entry", new { p_id = logId, p_version = version });
    public Task SaveVehicleAsync(Vehicle vehicle) => Rpc<object>("save_vehicle", new { p_vehicle = vehicle });
    public Task SaveSettingsAsync(Preferences settings) => Rpc<object>("save_settings", new { p_settings = settings });

    public Task SaveOilChangeAsync(OilChange item) => Rpc<object>("save_oil_change", new { p_oil_change = item });
    public Task DeleteOilChangeAsync(OilChange item) => Rpc<object>("delete_oil_change", new { p_id = item.Id, p_version = item.UpdatedAt });

    private async Task<T?> Rpc<T>(string name, object? body = null)
    {
        using var response = await SendAsync(HttpMethod.Post, "/rest/v1/rpc/" + name, () => JsonContent.Create(body ?? new { }, options: Json));
        if (response.StatusCode == HttpStatusCode.NoContent)
            return default;
        return await response.Content.ReadFromJsonAsync<T>(Json);
    }

    public async Task UploadAsync(string path, string dataUrl)
    {
        var bytes = Convert.FromBase64String(dataUrl[(dataUrl.IndexOf(',') + 1)..]);
        using var response = await SendAsync(HttpMethod.Post, "/storage/v1/object/fuellens-photos/" + path, () =>
        {
            var body = new ByteArrayContent(bytes);
            body.Headers.ContentType = new MediaTypeHeaderValue("image/jpeg");
            return body;
        }, upsert: true);
    }

    public async Task<string?> SignedPhotoAsync(string path)
    {
        using var response = await SendAsync(HttpMethod.Post, "/storage/v1/object/sign/fuellens-photos/" + path,
            () => JsonContent.Create(new { expiresIn = 120 }));
        var data = await response.Content.ReadFromJsonAsync<JsonElement>();
        return data.TryGetProperty("signedURL", out var url) ? auth.Url + "/storage/v1" + url.GetString() : null;
    }

    public async Task RemovePhotosAsync(IEnumerable<string> paths)
    {
        var prefixes = paths.Distinct().ToArray();
        if (prefixes.Length == 0)
            return;

        using var response = await SendAsync(HttpMethod.Delete, "/storage/v1/object/fuellens-photos",
            () => JsonContent.Create(new { prefixes }));
    }

    private async Task<HttpResponseMessage> SendAsync(HttpMethod method, string path, Func<HttpContent> body, bool upsert = false)
    {
        for (var attempt = 0; ; attempt++)
        {
            var token = await auth.TokenAsync(attempt != 0);
            if (token is null)
                throw new ApiException(HttpStatusCode.Unauthorized, "Please sign in again to continue.");
            using var request = new HttpRequestMessage(method, auth.Url + path) { Content = body() };
            request.Headers.Add("apikey", auth.Key);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            if (upsert)
                request.Headers.TryAddWithoutValidation("x-upsert", "true");
            var response = await http.SendAsync(request);
            if (response.IsSuccessStatusCode)
                return response;
            using (response)
            {
                if (response.StatusCode == HttpStatusCode.Unauthorized && attempt == 0)
                    continue;
                var message = await response.Content.ReadAsStringAsync();
                if (response.StatusCode == HttpStatusCode.Forbidden)
                    message = "This account no longer has access to FuelLens.";
                else
                {
                    try
                    {
                        using var error = JsonDocument.Parse(message);
                        message = error.RootElement.TryGetProperty("message", out var detail) ? detail.GetString() : null;
                    }
                    catch (JsonException) { message = null; }
                }
                throw new ApiException(response.StatusCode, message ?? "FuelLens could not complete the request. Try again.");
            }
        }
    }
}
