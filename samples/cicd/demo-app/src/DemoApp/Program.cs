using System.Net;
using System.Reflection;
using Prometheus;

var builder = WebApplication.CreateBuilder(args);
builder.Services.AddHealthChecks();
var app = builder.Build();

app.UseHttpMetrics();

app.MapGet("/", (IConfiguration config) =>
{
    var info = AppInfo.Read(config);
    return Results.Content($"""
        <!DOCTYPE html>
        <html lang="zh-Hant">
        <head><meta charset="utf-8"><title>Demo App</title></head>
        <body>
          <h1>Demo App</h1>
          <p>版本:<strong>{WebUtility.HtmlEncode(info.Version)}</strong></p>
          <p>Pod:{WebUtility.HtmlEncode(info.Host)}</p>
          <p>來自 Vault 的訊息:{WebUtility.HtmlEncode(info.Greeting)}</p>
        </body>
        </html>
        """, "text/html; charset=utf-8");
});
app.MapGet("/api/info", (IConfiguration config) => AppInfo.Read(config));
app.MapHealthChecks("/healthz");
app.MapMetrics();

app.Run();

public record AppInfo(string Version, string Host, string Greeting)
{
    // CI 以 -p:InformationalVersion=<commit> 寫入
    private static readonly string BuildVersion =
        typeof(AppInfo).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()!.InformationalVersion;

    public static AppInfo Read(IConfiguration config) =>
        new(BuildVersion, Environment.MachineName, config["GREETING"] ?? "(未設定)");
}

public partial class Program;
