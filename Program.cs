using FuelLens;
using FuelLens.Services;
using Microsoft.AspNetCore.Components.Web;
using Microsoft.AspNetCore.Components.WebAssembly.Hosting;

var builder = WebAssemblyHostBuilder.CreateDefault(args);
builder.RootComponents.Add<App>("#app");
builder.RootComponents.Add<HeadOutlet>("head::after");
builder.Services.AddScoped(_ => new HttpClient());
builder.Services.AddScoped<AuthService>();
builder.Services.AddScoped<SupabaseService>();
builder.Services.AddScoped<AppState>();
builder.Services.AddSingleton<CalculationService>();
await builder.Build().RunAsync();
