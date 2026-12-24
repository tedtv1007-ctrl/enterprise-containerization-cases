using System.Net;
using System.Net.Http.Json;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Xunit;

public class AppTests(WebApplicationFactory<Program> factory) : IClassFixture<WebApplicationFactory<Program>>
{
    private HttpClient ClientWithGreeting(string greeting) =>
        factory.WithWebHostBuilder(b => b.UseSetting("GREETING", greeting)).CreateClient();

    [Fact]
    public async Task Info_returns_version_and_greeting()
    {
        var info = await ClientWithGreeting("hello")
            .GetFromJsonAsync<AppInfo>("/api/info", TestContext.Current.CancellationToken);

        Assert.Equal("hello", info!.Greeting);
        Assert.NotEmpty(info.Version);
    }

    [Fact]
    public async Task Home_page_encodes_the_greeting()
    {
        var html = await ClientWithGreeting("<script>x</script>")
            .GetStringAsync("/", TestContext.Current.CancellationToken);

        Assert.DoesNotContain("<script>", html);
        Assert.Contains("&lt;script&gt;", html);
    }

    [Theory]
    [InlineData("/healthz")]
    [InlineData("/metrics")]
    public async Task Operational_endpoints_answer(string path)
    {
        var response = await factory.CreateClient().GetAsync(path, TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
    }
}
