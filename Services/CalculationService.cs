using System.Globalization;
using FuelLens.Models;

namespace FuelLens.Services;

public readonly record struct DateRange(DateOnly Start, DateOnly End)
{
    public bool Contains(DateOnly date) => date >= Start && date <= End;

    public static DateRange For(string period, DateOnly today)
    {
        var month = new DateOnly(today.Year, today.Month, 1);
        var week = today.AddDays(-(((int)today.DayOfWeek + 6) % 7));
        var year = new DateOnly(today.Year, 1, 1);
        return period switch
        {
            "Daily" => new(today, today),
            "Weekly" => new(week, week.AddDays(6)),
            "Yearly" => new(year, year.AddYears(1).AddDays(-1)),
            _ => new(month, month.AddMonths(1).AddDays(-1))
        };
    }
}

public record DistanceSegment(Guid LogId, DateOnly Start, DateOnly End, decimal Distance);
public record MileageSegment(DateOnly Start, DateOnly End, decimal Distance, decimal Litres)
{
    public decimal Mileage => Distance / Litres;
}

public record Summary(decimal Expense, decimal? Distance, decimal Litres, decimal? ActualMileage,
    decimal? ExpensePerKm, decimal? EstimatedLitres, decimal? EstimatedCost, int Refills, decimal? Latest,
    decimal UnallocatedDistance, decimal? EstimatedMileage);

public record TrendPoint(string Label, decimal Expense, decimal? Distance, decimal? Consumption, decimal? Mileage);

public class CalculationService
{
    private static readonly CultureInfo India = CultureInfo.GetCultureInfo("en-IN");

    public static string Money(decimal value) => value.ToString("C2", India);
    public static string Number(decimal value, string format = "N1") => value.ToString(format, India);
    public static TimeZoneInfo Zone(string id) => TimeZoneInfo.FindSystemTimeZoneById(id);
    public static DateOnly Day(DateTimeOffset date, TimeZoneInfo zone) =>
        DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(date, zone).DateTime);
    public static DateOnly Today(string timezone) => Day(DateTimeOffset.UtcNow, Zone(timezone));
    public static DateTimeOffset ToInstant(DateTime local, TimeZoneInfo zone)
    {
        local = DateTime.SpecifyKind(local, DateTimeKind.Unspecified);
        if (zone.IsInvalidTime(local) || zone.IsAmbiguousTime(local))
            throw new InvalidOperationException("Choose a time outside the daylight-saving transition.");
        return new DateTimeOffset(local, zone.GetUtcOffset(local)).ToUniversalTime();
    }

    public static decimal Quantity(decimal amount, decimal price) => price > 0 ? Round(amount / price, 3) : 0;
    public static decimal Amount(decimal litres, decimal price) => Round(litres * price, 2);
    public static decimal Round(decimal value, int digits) => Math.Round(value, digits, MidpointRounding.AwayFromZero);

    public static string? ValidateReading(Vehicle vehicle, IEnumerable<OdometerLog> logs, OdometerLog candidate)
    {
        if (candidate.OdometerReading is < 0 or > 9_999_999_999.99m)
            return "Enter an odometer reading from 0 to 9,999,999,999.99 km.";
        if (candidate.ReadingType == "Replacement" && string.IsNullOrWhiteSpace(candidate.Notes))
            return "Add a note explaining the odometer replacement.";
        var other = logs.Where(log => log.VehicleId == vehicle.Id && log.Id != candidate.Id).ToArray();
        if (other.Any(log => log.ReadingDate == candidate.ReadingDate))
            return "A reading already exists at this time. Edit it or choose a different time.";
        var previous = other.Where(log => log.ReadingDate < candidate.ReadingDate).MaxBy(log => log.ReadingDate);
        var next = other.Where(log => log.ReadingDate > candidate.ReadingDate).MinBy(log => log.ReadingDate);
        if (candidate.ReadingType != "Replacement" && candidate.OdometerReading < (previous?.OdometerReading ?? vehicle.InitialOdometer))
            return "This reading is lower than the preceding reading. Check the value or record a replacement.";
        if (next is not null && next.ReadingType != "Replacement" && candidate.OdometerReading > next.OdometerReading)
            return "This reading is higher than the following reading.";
        return null;
    }

    public IReadOnlyList<DistanceSegment> Distances(IEnumerable<OdometerLog> source, TimeZoneInfo zone)
    {
        var segments = new List<DistanceSegment>();
        OdometerLog? previous = null;
        foreach (var log in source.OrderBy(log => log.ReadingDate))
        {
            if (previous is not null && log.ReadingType != "Replacement" && log.OdometerReading >= previous.OdometerReading)
                segments.Add(new(log.Id, Day(previous.ReadingDate, zone), Day(log.ReadingDate, zone), log.OdometerReading - previous.OdometerReading));
            previous = log;
        }
        return segments;
    }

    public IReadOnlyList<MileageSegment> Mileage(IEnumerable<FuelEntry> source, IEnumerable<OdometerLog> logs, TimeZoneInfo zone)
    {
        var byId = logs.ToDictionary(log => log.Id);
        var replacements = byId.Values.Where(log => log.ReadingType == "Replacement").Select(log => log.ReadingDate).ToArray();
        var result = new List<MileageSegment>();
        OdometerLog? full = null;
        decimal litres = 0;
        foreach (var entry in source.OrderBy(entry => entry.TransactionDate))
        {
            if (!byId.TryGetValue(entry.OdometerLogId, out var reading))
            {
                full = null;
                continue;
            }

            litres += entry.FuelQuantity;
            if (!entry.IsFullTank)
                continue;
            if (full is not null && litres > 0 && reading.OdometerReading > full.OdometerReading &&
                !replacements.Any(date => date > full.ReadingDate && date <= reading.ReadingDate))
                result.Add(new(Day(full.ReadingDate, zone), Day(reading.ReadingDate, zone),
                    reading.OdometerReading - full.OdometerReading, litres));
            full = reading;
            litres = 0;
        }
        return result;
    }

    public Summary Summarize(Vehicle? vehicle, Snapshot data, DateRange range)
    {
        if (vehicle is null)
            return new(0, null, 0, null, null, null, null, 0, null, 0, null);

        var zone = Zone(data.Settings.Timezone);
        var fuel = data.FuelEntries.Where(entry => entry.VehicleId == vehicle.Id).ToArray();
        var logs = data.OdometerLogs.Where(log => log.VehicleId == vehicle.Id).ToArray();
        var periodFuel = fuel.Where(entry => range.Contains(Day(entry.TransactionDate, zone))).ToArray();
        var segments = Distances(logs, zone).Where(segment => range.Contains(segment.Start) && range.Contains(segment.End)).ToArray();
        var mileage = Mileage(fuel, logs, zone).Where(segment => range.Contains(segment.Start) && range.Contains(segment.End)).ToArray();
        decimal? distance = segments.Length > 0 ? segments.Sum(segment => segment.Distance) : null;
        var expense = periodFuel.Sum(entry => entry.Amount);
        var litres = periodFuel.Sum(entry => entry.FuelQuantity);
        decimal? actual = mileage.Length > 0 ? mileage.Sum(cycle => cycle.Distance) / mileage.Sum(cycle => cycle.Litres) : null;
        var efficiency = actual ?? vehicle.ExpectedMileage;
        var latestPrice = fuel.Where(entry => Day(entry.TransactionDate, zone) <= range.End).MaxBy(entry => entry.TransactionDate)?.PricePerLitre;
        var price = litres > 0 ? expense / litres : latestPrice;
        var estimated = efficiency > 0 ? distance / efficiency : null;
        var latest = logs.Where(log => Day(log.ReadingDate, zone) <= range.End).MaxBy(log => log.ReadingDate)?.OdometerReading;
        return new(expense, distance, litres, actual, distance > 0 ? expense / distance : null, estimated,
            estimated * price, periodFuel.Length, latest, segments.Where(s => s.Start != s.End).Sum(s => s.Distance),
            actual is null ? vehicle.ExpectedMileage : null);
    }

    public TrendPoint[] Trend(Vehicle? vehicle, Snapshot snapshot, DateRange range, bool monthly)
    {
        var result = new List<TrendPoint>();
        var cursor = range.Start;
        while (cursor <= range.End)
        {
            var next = monthly ? new DateOnly(cursor.Year, cursor.Month, 1).AddMonths(1) :
                cursor.AddDays(range.End.DayNumber - range.Start.DayNumber > 14 ? 7 : 1);
            var end = next.AddDays(-1);
            var period = new DateRange(cursor, end > range.End ? range.End : end);
            var summary = Summarize(vehicle, snapshot, period);
            result.Add(new(cursor.ToString(monthly ? "MMM yy" : "dd MMM", CultureInfo.InvariantCulture),
                summary.Expense, summary.Distance, summary.EstimatedLitres, summary.ActualMileage));
            cursor = next;
        }
        return result.ToArray();
    }
}
