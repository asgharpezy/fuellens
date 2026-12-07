using System.Text.Json;
using FuelLens.Models;
using Microsoft.JSInterop;

namespace FuelLens.Services;

public sealed class AppState(AuthService auth, SupabaseService api, IJSRuntime js)
{
    public Snapshot Data { get; private set; } = Snapshot.Empty;
    public Profile? Profile { get; private set; }
    public bool IsDemo { get; private set; }
    public bool DemoEnabled => auth.DemoEnabled;
    public bool Configured => auth.Configured;
    public bool Online { get; private set; } = true;
    public bool Ready { get; private set; }
    public bool Denied { get; private set; }
    public bool UpdateAvailable { get; private set; }
    public bool Syncing { get; private set; }
    public string? Message { get; private set; }
    public bool MessageIsError { get; private set; }
    public string? SignInError { get; private set; }
    public List<PendingEntry> Pending { get; private set; } = [];
    public Vehicle? SelectedVehicle => Data.Vehicles.FirstOrDefault(v => v.Id == SelectedId && v.IsActive)
        ?? Data.Vehicles.FirstOrDefault(v => v.Id == Data.Settings.DefaultVehicleId && v.IsActive)
        ?? Data.Vehicles.FirstOrDefault(v => v.IsActive);
    public event Action? Changed;
    private Guid? SelectedId { get; set; }
    private Snapshot server = Snapshot.Empty;
    private DotNetObjectReference<AppState>? connection;
    private readonly SemaphoreSlim syncLock = new(1, 1);
    private long notificationId;

    public async Task InitializeAsync()
    {
        if (Ready)
            return;

        try
        {
            connection = DotNetObjectReference.Create(this);
            Online = await js.InvokeAsync<bool>("fuel.bind", connection);
            var account = await auth.InitializeAsync();
            if (account is not null)
                await LoadAccountAsync(account);
            else
            {
                if (await js.InvokeAsync<CachedAccount?>("fuel.cache.get", "account") is { } previous)
                    await js.InvokeVoidAsync("fuel.cache.clear", previous.Profile.Id.ToString());
                if (DemoEnabled && await js.InvokeAsync<bool>("fuel.demo", "read"))
                    await EnterDemoAsync();
            }
        }
        catch (Exception ex) { SignInError = ex.Message; }
        finally
        {
            Ready = true;
            Notify();
        }
    }

    public async Task AuthenticateAsync(string username, string password, bool register)
    {
        RequireOnline();
        var account = await auth.AuthenticateAsync(username, password, register);
        await js.InvokeVoidAsync("fuel.demo", "disable");
        SelectedId = null;
        IsDemo = false;
        SignInError = null;
        await LoadAccountAsync(account);
        Notify();
    }

    private async Task LoadAccountAsync(string account)
    {
        Profile = null;
        Denied = false;
        var previous = await js.InvokeAsync<CachedAccount?>("fuel.cache.get", "account");
        await js.InvokeVoidAsync("fuel.cache.claim", account);
        if (previous?.Profile.Id.ToString() != account)
            previous = null;

        if (Online)
        {
            try
            {
                Profile = await api.ProfileAsync();
                Denied = Profile is null;
                if (Denied)
                    await js.InvokeVoidAsync("fuel.cache.clear", account);
            }
            catch (HttpRequestException) { Online = false; }
            catch (JSException) { Online = false; }
            catch (ApiException ex) when (ex.AccessDenied)
            {
                await js.InvokeVoidAsync("fuel.cache.clear", account);
                throw;
            }
        }
        if (Denied)
            return;

        Profile ??= previous?.Profile;
        if (Profile is null)
            return;

        server = await js.InvokeAsync<Snapshot?>("fuel.cache.get", DataKey) ?? Snapshot.Empty;
        Pending = await ReadQueueAsync();
        ApplyPending();
        if (Online)
        {
            await RememberAccountAsync();
            await SynchronizeAsync();
        }
        await ApplyThemeAsync(Data.Settings.Theme);
        await js.InvokeVoidAsync("fuel.reminder.configure", Data.Settings.ReminderEnabled, Data.Settings.ReminderTime, Data.Settings.Timezone);
    }

    public async Task EnterDemoAsync()
    {
        if (!DemoEnabled)
            return;
        await js.InvokeVoidAsync("fuel.cache.clear");
        await js.InvokeVoidAsync("fuel.demo", "enable");
        Denied = false;
        IsDemo = true;
        Profile = DemoData.Profile;
        server = DemoData.Create();
        SelectedId = null;
        Pending = [];
        ApplyPending();
    }

    public async Task LogoutAsync()
    {
        await syncLock.WaitAsync();
        try
        {
            await auth.SignOutAsync();
            var owner = Profile?.Id.ToString();
            await js.InvokeVoidAsync("fuel.cache.clear", owner);
            await js.InvokeVoidAsync("fuel.demo", "disable");
            Data = server = Snapshot.Empty;
            Pending = [];
            Profile = null;
            SelectedId = null;
            IsDemo = Denied = false;
            SignInError = null;
            Notify();
        }
        finally { syncLock.Release(); }
    }

    public void Select(Guid id)
    {
        SelectedId = id;
        Notify();
    }

    public async Task SaveVehicleAsync(Vehicle vehicle, string? photo = null)
    {
        RequireAccount();
        if (IsDemo)
        {
            var vehicles = server.Vehicles.Where(v => v.Id != vehicle.Id)
                .Select(v => vehicle.IsDefault ? v with { IsDefault = false } : v).Append(vehicle).ToArray();
            var settings = vehicle.IsDefault && vehicle.IsActive ? server.Settings with { DefaultVehicleId = vehicle.Id } : server.Settings;
            server = server with { Vehicles = vehicles, Settings = settings };
        }
        else
        {
            RequireOnline();
            var old = Data.Vehicles.FirstOrDefault(item => item.Id == vehicle.Id)?.ImagePath;
            if (photo is not null && Data.Settings.RetainImages)
            {
                var path = $"{Profile!.Id}/vehicle-{Guid.NewGuid()}.jpg";
                await api.UploadAsync(path, photo);
                vehicle = vehicle with { ImagePath = path };
            }
            await api.SaveVehicleAsync(vehicle);
            await CleanupAsync(old, vehicle.ImagePath);
            await ReloadAsync();
        }
        ApplyPending();
    }

    public async Task SavePreferencesAsync(Preferences preferences)
    {
        RequireAccount();
        if (IsDemo)
            server = server with { Settings = preferences };
        else
        {
            RequireOnline();
            await api.SaveSettingsAsync(preferences);
            await ReloadAsync();
        }
        await ApplyThemeAsync(preferences.Theme);
        await js.InvokeVoidAsync("fuel.reminder.configure", preferences.ReminderEnabled, preferences.ReminderTime, preferences.Timezone);
        ApplyPending();
    }

    public async Task SaveOilChangeAsync(OilChange item)
    {
        RequireAccount();
        if (IsDemo)
        {
            if (server.OilChanges.Any(previous => previous.Id != item.Id && previous.VehicleId == item.VehicleId
                && previous.ChangedOn == item.ChangedOn && previous.OilChangeKm == item.OilChangeKm))
                throw new InvalidOperationException("An oil change already exists at this date and kilometre.");

            server = server with { OilChanges = server.OilChanges.Where(previous => previous.Id != item.Id).Append(item).ToArray() };
            ApplyPending();
            return;
        }

        RequireOnline();
        await api.SaveOilChangeAsync(item);
        await ReloadAsync();
    }

    public async Task DeleteOilChangeAsync(OilChange item)
    {
        RequireAccount();
        if (IsDemo)
        {
            server = server with { OilChanges = server.OilChanges.Where(previous => previous.Id != item.Id).ToArray() };
            ApplyPending();
            return;
        }

        RequireOnline();
        await api.DeleteOilChangeAsync(item);
        await ReloadAsync();
    }

    public async Task SaveEntryAsync(PendingEntry entry)
    {
        RequireAccount();
        if (IsDemo)
        {
            server = Merge(server, entry);
            ApplyPending();
            Tell("Entry saved to this demo.");
            return;
        }

        var editing = entry.Log.UpdatedAt is not null;
        if (editing)
        {
            RequireOnline();
            try { await SendEntryAsync(entry); }
            catch (ApiException ex)
            {
                if (ex.AccessDenied)
                    await RevokeAsync();
                else
                    await ReloadAsync();
                throw;
            }
            await ReloadAsync();
            Tell("Changes saved.");
            return;
        }

        await syncLock.WaitAsync();
        try
        {
            await PutQueueAsync(entry);
            Pending = await ReadQueueAsync();
        }
        finally { syncLock.Release(); }
        ApplyPending();
        if (Online)
            await SynchronizeAsync();
        if (Pending.Find(item => item.OperationId == entry.OperationId) is { } queued)
            Tell(queued.Error is null ? "Saved on this device. FuelLens will sync when connected." : "Saved on this device. Review the sync issue in History.", queued.Error is not null);
        else if (Profile is not null)
            Tell("Entry saved.");
    }

    public async Task DeleteEntryAsync(Guid logId)
    {
        RequireAccount();
        var current = Data.OdometerLogs.First(item => item.Id == logId);
        if (Pending.Any(item => item.Log.Id == logId))
        {
            await DiscardAsync(Pending.First(item => item.Log.Id == logId).OperationId);
            return;
        }
        if (IsDemo)
            server = server with { OdometerLogs = server.OdometerLogs.Where(log => log.Id != logId).ToArray(),
                FuelEntries = server.FuelEntries.Where(fuel => fuel.OdometerLogId != logId).ToArray() };
        else
        {
            RequireOnline();
            var receipt = Data.FuelEntries.FirstOrDefault(item => item.OdometerLogId == logId)?.ReceiptImagePath;
            await api.DeleteEntryAsync(logId, current.UpdatedAt);
            await CleanupAsync(current.ImagePath, null, receipt);
            await ReloadAsync();
        }
        ApplyPending();
    }

    public async Task DiscardAsync(Guid operation)
    {
        await syncLock.WaitAsync();
        try
        {
            var entry = Pending.FirstOrDefault(item => item.OperationId == operation);
            if (entry is null)
                return;
            await RemoveQueueAsync(operation);
            Pending = await ReadQueueAsync();
            ApplyPending();
        }
        finally { syncLock.Release(); }
    }

    public async Task SynchronizeAsync(bool retry = false)
    {
        if (!Online || Profile is null || IsDemo)
            return;

        await syncLock.WaitAsync();
        if (!Online || Profile is null || IsDemo)
        {
            syncLock.Release();
            return;
        }
        Syncing = true;
        Notify();
        try
        {
            if (await api.ProfileAsync() is null)
            {
                await RevokeAsync();
                return;
            }
            Pending = await ReadQueueAsync();
            foreach (var entry in Pending.OrderBy(item => item.Log.ReadingDate).ToArray())
            {
                if (entry.Error is not null && !retry)
                    continue;
                try
                {
                    await SendEntryAsync(entry);
                    await RemoveQueueAsync(entry.OperationId);
                }
                catch (ApiException ex) when (!ex.AccessDenied)
                {
                    await PutQueueAsync(entry with { Error = ex.Message });
                }
            }
            Pending = await ReadQueueAsync();
            await ReloadAsync();
            await js.InvokeVoidAsync("fuel.cache.set", "account", new CachedAccount(Profile!));
        }
        catch (ApiException ex) when (ex.AccessDenied) { await RevokeAsync(); }
        catch (Exception ex) when (ex is HttpRequestException or JSException)
        {
            Tell("Sync is temporarily unavailable. Pending entries are still on this device.", true);
        }
        finally
        {
            Syncing = false;
            syncLock.Release();
            Notify();
        }
    }

    public async Task<string?> PhotoAsync(string? path)
    {
        if (IsDemo || string.IsNullOrEmpty(path))
            return null;
        RequireOnline();
        return await api.SignedPhotoAsync(path);
    }

    public ValueTask ExportAsync(string text) => js.InvokeVoidAsync("fuel.download", "fuellens-history.csv", text, "text/csv", true);

    public ValueTask ExportAccountAsync()
    {
        RequireAccount();
        var document = JsonSerializer.Serialize(new { Profile, Data, PendingEntryIds = Pending.Select(item => item.Log.Id) },
            new JsonSerializerOptions(JsonSerializerDefaults.Web) { WriteIndented = true, PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower });
        return js.InvokeVoidAsync("fuel.download", "fuellens-data.json", document, "application/json", false);
    }
    public ValueTask ApplyThemeAsync(string theme) => js.InvokeVoidAsync("fuel.theme", theme.ToLowerInvariant());

    public void Tell(string message, bool error = false)
    {
        Message = message;
        MessageIsError = error;
        var id = ++notificationId;
        Notify();
        _ = ClearAfterDelay(id);
    }

    public void Dismiss()
    {
        notificationId++;
        Message = null;
        Notify();
    }

    [JSInvokable]
    public async Task ConnectionChanged(bool online)
    {
        Online = online;
        Notify();
        if (online)
            await SynchronizeAsync();
    }

    [JSInvokable]
    public void NewVersion()
    {
        UpdateAvailable = true;
        Notify();
    }

    [JSInvokable]
    public async Task SessionChanged(string? account)
    {
        if (!Ready || IsDemo || Profile is null || string.Equals(Profile.Id.ToString(), account, StringComparison.OrdinalIgnoreCase))
            return;

        await syncLock.WaitAsync();
        try
        {
            if (Profile is not null && !string.Equals(Profile.Id.ToString(), account, StringComparison.OrdinalIgnoreCase))
                await RevokeAsync();
        }
        finally { syncLock.Release(); }
    }

    private async Task SendEntryAsync(PendingEntry entry)
    {
        var log = entry.Log;
        var fuel = entry.Fuel;
        var priorLog = server.OdometerLogs.FirstOrDefault(item => item.Id == log.Id);
        var priorFuel = server.FuelEntries.FirstOrDefault(item => item.OdometerLogId == log.Id);
        if (entry.OdometerPhoto is not null)
        {
            var path = $"{Profile!.Id}/{entry.OperationId}-odometer.jpg";
            await api.UploadAsync(path, entry.OdometerPhoto);
            log = log with { ImagePath = path };
        }
        if (fuel is not null && entry.ReceiptPhoto is not null)
        {
            var path = $"{Profile!.Id}/{entry.OperationId}-receipt.jpg";
            await api.UploadAsync(path, entry.ReceiptPhoto);
            fuel = fuel with { ReceiptImagePath = path };
        }
        await api.SaveEntryAsync(entry with { Log = log, Fuel = fuel });
        await CleanupAsync(priorLog?.ImagePath, log.ImagePath,
            priorFuel?.ReceiptImagePath != fuel?.ReceiptImagePath ? priorFuel?.ReceiptImagePath : null);
    }

    private async Task CleanupAsync(string? old, string? current, string? receipt = null)
    {
        try { await api.RemovePhotosAsync(new[] { old != current ? old : null, receipt }.OfType<string>()); }
        catch (Exception ex) when (ex is ApiException or HttpRequestException or JSException)
        {
            Tell("The entry was saved. A previous photo could not be removed.", true);
        }
    }

    private async Task ReloadAsync()
    {
        server = await api.SnapshotAsync();
        await js.InvokeVoidAsync("fuel.cache.set", DataKey, server);
        ApplyPending();
    }

    private async Task RevokeAsync()
    {
        await js.InvokeVoidAsync("fuel.cache.clear", Profile?.Id.ToString());
        Data = server = Snapshot.Empty;
        Pending = [];
        Profile = null;
        Denied = true;
        Notify();
    }

    private void ApplyPending()
    {
        Data = Pending.Aggregate(server, Merge);
        Notify();
    }

    private static Snapshot Merge(Snapshot snapshot, PendingEntry entry) => snapshot with
    {
        OdometerLogs = snapshot.OdometerLogs.Where(log => log.Id != entry.Log.Id).Append(entry.Log).ToArray(),
        FuelEntries = snapshot.FuelEntries.Where(fuel => fuel.OdometerLogId != entry.Log.Id)
            .Concat(entry.Fuel is { } fuel ? [fuel] : []).ToArray()
    };

    private async Task ClearAfterDelay(long id)
    {
        await Task.Delay(5500);
        if (id == notificationId)
            Dismiss();
    }

    private string DataKey => $"data:{Profile!.Id}";
    private async Task<List<PendingEntry>> ReadQueueAsync() =>
        await js.InvokeAsync<List<PendingEntry>>("fuel.cache.queue", Profile!.Id.ToString());
    private ValueTask PutQueueAsync(PendingEntry entry) =>
        js.InvokeVoidAsync("fuel.cache.queuePut", Profile!.Id.ToString(), entry.OperationId, entry);
    private ValueTask RemoveQueueAsync(Guid operation) =>
        js.InvokeVoidAsync("fuel.cache.queueRemove", Profile!.Id.ToString(), operation);
    private ValueTask RememberAccountAsync() => js.InvokeVoidAsync("fuel.cache.set", "account", new CachedAccount(Profile!));
    private void RequireOnline()
    {
        if (!Online)
            throw new InvalidOperationException("Connect to the internet to make this change.");
    }
    private void RequireAccount()
    {
        if (Profile is null)
            throw new InvalidOperationException("Sign in to continue.");
    }
    private void Notify() => Changed?.Invoke();
    public record CachedAccount(Profile Profile);
}
