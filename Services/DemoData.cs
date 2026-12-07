using FuelLens.Models;

namespace FuelLens.Services;

public static class DemoData
{
    public static Profile Profile { get; } = new(Guid.Parse("557614cb-d99c-40d3-bb60-fa5d087b5879"), "Demo Driver", "driver@example.test", null);

    public static Snapshot Create()
    {
        var car = new Vehicle { VehicleName = "City Cruiser", Manufacturer = "Honda", Model = "City", RegistrationNumber = "MH 02 FL 4826",
            InitialOdometer = 46600, ExpectedMileage = 15.5m, TankCapacity = 40, IsDefault = true };
        var bike = new Vehicle { VehicleName = "Weekend Rider", VehicleType = "Bike", Manufacturer = "Royal Enfield", Model = "Hunter 350",
            InitialOdometer = 9300, ExpectedMileage = 31, TankCapacity = 13 };
        var zone = CalculationService.Zone("Asia/Kolkata");
        var today = CalculationService.Today(zone.Id);
        var first = new DateOnly(today.Year, today.Month, 1);
        var logs = new List<OdometerLog>();
        var fuel = new List<FuelEntry>();
        var date = first.AddMonths(-5);
        var index = 0;
        while (date <= today)
        {
            var days = Math.Min(DateTime.DaysInMonth(date.Year, date.Month),
                date.Month == today.Month && date.Year == today.Year ? today.Day : 28);
            foreach (var day in new[] { 1, 7, 13, 19, 25, 28 }.Where(day => day <= days).Append(days).Distinct())
            {
                var dayDate = new DateOnly(date.Year, date.Month, day);
                var morning = CalculationService.ToInstant(dayDate.ToDateTime(new(8, 10)), zone);
                var reading = 46700 + index * 64;
                logs.Add(new() { VehicleId = car.Id, ReadingDate = morning, OdometerReading = reading, ReadingType = "Start of day" });
                var log = new OdometerLog { VehicleId = car.Id, ReadingDate = morning.AddHours(6), OdometerReading = reading + 46 + index % 4 * 3 };
                logs.Add(log);
                if (index % 2 == 0 || date == first)
                {
                    var amount = 450 + index % 7 * 75;
                    fuel.Add(new() { VehicleId = car.Id, TransactionDate = log.ReadingDate, OdometerLogId = log.Id,
                        Amount = amount, PricePerLitre = 103.48m, FuelQuantity = CalculationService.Quantity(amount, 103.48m),
                        IsFullTank = index % 4 == 0, FuelStation = index % 3 == 0 ? "IndianOil Express" : "Shell Fuel Station" });
                }
                index++;
            }
            date = date.AddMonths(1);
        }
        return new([car, bike], logs.ToArray(), fuel.ToArray(), new() { DefaultVehicleId = car.Id })
        {
            OilChanges =
            [
                new() { VehicleId = car.Id, ChangedOn = today.AddDays(-24), OilChangeKm = 48_240,
                    ObservedOdometerKm = 48_240, Notes = "Engine oil and filter replaced." }
            ]
        };
    }
}
