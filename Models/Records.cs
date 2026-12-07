namespace FuelLens.Models;

public record Profile(Guid Id, string FullName, string? Email, string? AvatarUrl)
{
    public string? Username { get; init; }
}

public record Vehicle
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public string VehicleName { get; init; } = "";
    public string VehicleType { get; init; } = "Car";
    public string Manufacturer { get; init; } = "";
    public string Model { get; init; } = "";
    public string? RegistrationNumber { get; init; }
    public string FuelType { get; init; } = "Petrol";
    public decimal? TankCapacity { get; init; }
    public decimal InitialOdometer { get; init; }
    public decimal? ExpectedMileage { get; init; }
    public string? ImagePath { get; init; }
    public bool IsDefault { get; init; }
    public bool IsActive { get; init; } = true;
    public DateTimeOffset? UpdatedAt { get; init; }
}

public record OdometerLog
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public Guid VehicleId { get; init; }
    public DateTimeOffset ReadingDate { get; init; }
    public decimal OdometerReading { get; init; }
    public string ReadingType { get; init; } = "Reading";
    public string? ImagePath { get; init; }
    public decimal? OcrDetectedValue { get; init; }
    public decimal? OcrConfidence { get; init; }
    public bool IsManuallyCorrected { get; init; }
    public string? Notes { get; init; }
    public DateTimeOffset? UpdatedAt { get; init; }
}

public record FuelEntry
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public Guid VehicleId { get; init; }
    public DateTimeOffset TransactionDate { get; init; }
    public decimal Amount { get; init; }
    public decimal PricePerLitre { get; init; }
    public decimal FuelQuantity { get; init; }
    public Guid OdometerLogId { get; init; }
    public bool IsFullTank { get; init; }
    public string? FuelStation { get; init; }
    public string? Location { get; init; }
    public string? ReceiptImagePath { get; init; }
    public string? Notes { get; init; }
    public DateTimeOffset? UpdatedAt { get; init; }
}

public record OilChange
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public Guid VehicleId { get; init; }
    public DateOnly ChangedOn { get; init; }
    public decimal OilChangeKm { get; init; }
    public decimal? ObservedOdometerKm { get; init; }
    public string? Notes { get; init; }
    public DateTimeOffset? UpdatedAt { get; init; }
}

public record Preferences
{
    public Guid? DefaultVehicleId { get; init; }
    public string Currency { get; init; } = "INR";
    public string DistanceUnit { get; init; } = "km";
    public string Timezone { get; init; } = "Asia/Kolkata";
    public string Theme { get; init; } = "System";
    public bool ReminderEnabled { get; init; }
    public string? ReminderTime { get; init; }
    public bool RetainImages { get; init; }
}

public record Snapshot(Vehicle[] Vehicles, OdometerLog[] OdometerLogs, FuelEntry[] FuelEntries, Preferences Settings)
{
    public OilChange[] OilChanges { get; init; } = [];
    public static Snapshot Empty => new([], [], [], new());
}

public record PendingEntry(Guid OperationId, OdometerLog Log, FuelEntry? Fuel, string? OdometerPhoto = null,
    string? ReceiptPhoto = null, string? Error = null);

public record OcrResult(decimal? Value, decimal? Confidence, string Text);
