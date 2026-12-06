using System.Globalization;
using FuelLens.Helpers;
using FuelLens.Models;

namespace FuelLens.Services;

public record HistoryRow(OdometerLog Log, FuelEntry? Fuel, Vehicle? Vehicle, DistanceSegment? Segment)
{
    public string Title => Fuel is null ? Log.ReadingType == "Reading" ? "Odometer reading" : Log.ReadingType :
        Fuel.FuelStation ?? "Fuel refill";
    public string EditUrl => (Fuel is null ? "odometer/" : "add-fuel/") + Log.Id;

    public static HistoryRow[] All(Snapshot snapshot, CalculationService calc)
    {
        var zone = CalculationService.Zone(snapshot.Settings.Timezone);
        var segments = snapshot.OdometerLogs.GroupBy(log => log.VehicleId).SelectMany(group => calc.Distances(group, zone))
            .ToDictionary(segment => segment.LogId);
        var fuel = snapshot.FuelEntries.ToDictionary(entry => entry.OdometerLogId);
        var vehicles = snapshot.Vehicles.ToDictionary(vehicle => vehicle.Id);
        return snapshot.OdometerLogs.Select(log => new HistoryRow(log, fuel.GetValueOrDefault(log.Id),
            vehicles.GetValueOrDefault(log.VehicleId), segments.GetValueOrDefault(log.Id)))
            .OrderByDescending(row => row.Log.ReadingDate).ToArray();
    }

    public static string ToCsv(IEnumerable<HistoryRow> rows, string timezone)
    {
        var zone = CalculationService.Zone(timezone);
        var lines = rows.Select(row => string.Join(",", new[]
        {
            TimeZoneInfo.ConvertTime(row.Log.ReadingDate, zone).ToString("O", CultureInfo.InvariantCulture),
            row.Vehicle?.VehicleName, row.Fuel is null ? "Odometer" : "Fuel",
            row.Fuel?.Amount.ToString(CultureInfo.InvariantCulture), row.Fuel?.PricePerLitre.ToString(CultureInfo.InvariantCulture),
            row.Fuel?.FuelQuantity.ToString(CultureInfo.InvariantCulture), row.Log.OdometerReading.ToString(CultureInfo.InvariantCulture),
            row.Segment?.Distance.ToString(CultureInfo.InvariantCulture), row.Segment is null ? null : row.Segment.Start == row.Segment.End ? "Same day" : "Across days",
            row.Fuel?.IsFullTank.ToString(), row.Fuel?.FuelStation, row.Fuel?.Location, row.Fuel?.Notes ?? row.Log.Notes
        }.Select(Csv.Field)));
        return "Date and time,Vehicle,Type,Amount (INR),Price per litre (INR),Litres,Odometer (km),Distance (km),Distance attribution,Full tank,Station,Location,Notes\r\n" + string.Join("\r\n", lines);
    }
}
