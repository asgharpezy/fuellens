using FuelLens.Helpers;
using FuelLens.Models;
using FuelLens.Services;
using Xunit;

namespace FuelLens.Tests;

public class CalculationTests
{
    private readonly CalculationService calc = new();
    private readonly Vehicle car = new() { InitialOdometer = 900, ExpectedMileage = 16 };
    private static readonly TimeZoneInfo India = CalculationService.Zone("Asia/Kolkata");

    [Fact]
    public void FuelConversionsUseDecimalAndHandleZeroPrice()
    {
        Assert.Equal(9.664m, CalculationService.Quantity(1000m, 103.48m));
        Assert.Equal(1000.03m, CalculationService.Amount(9.664m, 103.48m));
        Assert.Equal(0m, CalculationService.Quantity(100m, 0m));
        Assert.Contains("1,00,000.00", CalculationService.Money(100000));
    }

    [Fact]
    public void DailyReportIncludesOnlyDistanceBetweenSameDayReadings()
    {
        var logs = new[] { Log(1000, 2, 8), Log(1060, 2, 18), Log(1090, 3, 8) };
        var data = Snapshot.Empty with { OdometerLogs = logs };
        var first = new DateOnly(2026, 12, 2);
        var second = first.AddDays(1);
        Assert.Equal(60, calc.Summarize(car, data, new(first, first)).Distance);
        Assert.Null(calc.Summarize(car, data, new(second, second)).Distance);
        var weekly = calc.Summarize(car, data, DateRange.For("Weekly", first));
        Assert.Equal(90, weekly.Distance);
        Assert.Equal(30, weekly.UnallocatedDistance);
    }

    [Fact]
    public void ReportsUseKolkataAndCalendarBoundaries()
    {
        var instant = DateTimeOffset.Parse("2026-11-30T18:45:00Z");
        Assert.Equal(new(2026, 12, 1), CalculationService.Day(instant, India));
        Assert.Equal(new(2026, 11, 30), CalculationService.Day(instant, TimeZoneInfo.Utc));
        Assert.Equal(new DateRange(new(2026, 12, 1), new(2026, 12, 31)), DateRange.For("Monthly", new(2026, 12, 2)));
        Assert.Equal(new DateRange(new(2026, 11, 30), new(2026, 12, 6)), DateRange.For("Weekly", new(2026, 12, 2)));
        Assert.Equal(new DateRange(new(2026, 1, 1), new(2026, 12, 31)), DateRange.For("Yearly", new(2026, 12, 2)));
        Assert.Throws<InvalidOperationException>(() =>
            CalculationService.ToInstant(new(2026, 3, 8, 2, 15, 0), CalculationService.Zone("America/New_York")));
    }

    [Fact]
    public void FullTankMileageIncludesPartialRefillsButExcludesOpeningFill()
    {
        var logs = new[] { Log(1000, 2, 9), Log(1110, 3, 9), Log(1300, 4, 9) };
        var fuel = new[] { Fuel(logs[0], 30, true), Fuel(logs[1], 4, false), Fuel(logs[2], 16, true) };
        var cycle = Assert.Single(calc.Mileage(fuel, logs, India));
        Assert.Equal(20, cycle.Litres);
        Assert.Equal(15, cycle.Mileage);
        var result = calc.Summarize(car, new([car], logs, fuel, new()), DateRange.For("Monthly", new(2026, 12, 6)));
        Assert.Equal(5000, result.Expense);
        Assert.Equal(50, result.Litres);
        Assert.Equal(20, result.EstimatedLitres);
        Assert.Equal(2000, result.EstimatedCost);
    }

    [Fact]
    public void ReplacementSplitsMileageAndDistance()
    {
        var opening = Log(1000, 2, 9);
        var reset = Log(10, 3, 9) with { ReadingType = "Replacement", Notes = "Cluster replaced" };
        var closing = Log(70, 4, 9);
        Assert.Empty(calc.Mileage([Fuel(opening, 20, true), Fuel(closing, 15, true)], [opening, reset, closing], India));
        Assert.Equal(60, Assert.Single(calc.Distances([opening, reset, closing], India)).Distance);
        Assert.NotNull(CalculationService.ValidateReading(car, [opening], reset with { Notes = null }));
        Assert.Null(CalculationService.ValidateReading(car, [opening, closing], reset));
    }

    [Fact]
    public void BackdatedAndEditedReadingsCheckBothNeighboursAndDuplicateTimestamps()
    {
        var first = Log(1000, 2, 8);
        var last = Log(1100, 2, 20);
        var middle = Log(1050, 2, 13);
        Assert.Null(CalculationService.ValidateReading(car, [first, last], middle));
        Assert.NotNull(CalculationService.ValidateReading(car, [first, last], middle with { OdometerReading = 1101 }));
        Assert.NotNull(CalculationService.ValidateReading(car, [first, last], middle with { OdometerReading = 999 }));
        Assert.NotNull(CalculationService.ValidateReading(car, [first, last], middle with { ReadingDate = last.ReadingDate }));
        Assert.Null(CalculationService.ValidateReading(car, [first, middle, last], middle with { OdometerReading = 1058 }));
        Assert.Equal(100, Assert.Single(calc.Distances([first, last], India)).Distance);
    }

    [Fact]
    public void NoDistanceOrMileageProducesUnavailableRatios()
    {
        var day = new DateOnly(2026, 12, 1);
        var report = calc.Summarize(car with { ExpectedMileage = null }, Snapshot.Empty, new(day, day));
        Assert.Null(report.Distance);
        Assert.Null(report.ExpensePerKm);
        Assert.Null(report.EstimatedCost);
        Assert.Equal(0, report.Expense);
    }

    [Fact]
    public void CsvEscapesQuotesAndSpreadsheetFormulas()
    {
        Assert.Equal("\"'=SUM(A1)\"", Csv.Field("=SUM(A1)"));
        Assert.Equal("\"A \"\"quoted\"\" name\"", Csv.Field("A \"quoted\" name"));
    }

    private OdometerLog Log(decimal reading, int day, int hour) => new()
    {
        VehicleId = car.Id, OdometerReading = reading,
        ReadingDate = CalculationService.ToInstant(new(2026, 12, day, hour, 0, 0), India)
    };

    private FuelEntry Fuel(OdometerLog log, decimal litres, bool full) => new()
    {
        VehicleId = car.Id, OdometerLogId = log.Id, TransactionDate = log.ReadingDate,
        Amount = litres * 100, PricePerLitre = 100, FuelQuantity = litres, IsFullTank = full
    };
}
