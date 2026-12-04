using System.Net;
using System.Text;
using Microsoft.AspNetCore.Mvc.Testing;

namespace Benchmark.Tests;

public class ApiTests : IClassFixture<WebApplicationFactory<Program>>
{
    private readonly HttpClient _client;

    public ApiTests(WebApplicationFactory<Program> factory) => _client = factory.CreateClient();

    private Task<HttpResponseMessage> Post(string json, bool withContentType)
    {
        HttpContent content = withContentType
            ? new StringContent(json, Encoding.UTF8, "application/json")
            : new ByteArrayContent(Encoding.UTF8.GetBytes(json)); // no Content-Type header
        return _client.PostAsync("/items", content);
    }

    [Fact]
    public async Task GetAndPost()
    {
        // POST a valid item
        var res = await Post("""{"name":"apple","price":1.5}""", true);
        var body = await res.Content.ReadAsStringAsync();
        Assert.Equal(HttpStatusCode.Created, res.StatusCode);
        Assert.Equal("""{"id":1,"name":"apple","price":1.5}""", body);

        // POST an invalid item (missing name)
        Assert.Equal(HttpStatusCode.BadRequest, (await Post("""{"price":2}""", true)).StatusCode);

        // POST malformed JSON
        Assert.Equal(HttpStatusCode.BadRequest, (await Post("{not json", true)).StatusCode);

        // POST without a Content-Type header is still accepted
        res = await Post("""{"name":"pear","price":2}""", false);
        Assert.Equal(HttpStatusCode.Created, res.StatusCode);
        Assert.Contains("\"id\":2", await res.Content.ReadAsStringAsync());

        // GET the item back
        res = await _client.GetAsync("/items/1");
        Assert.Equal(HttpStatusCode.OK, res.StatusCode);
        Assert.Equal("""{"id":1,"name":"apple","price":1.5}""", await res.Content.ReadAsStringAsync());

        // GET a missing item / invalid id
        Assert.Equal(HttpStatusCode.NotFound, (await _client.GetAsync("/items/99")).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await _client.GetAsync("/items/abc")).StatusCode);

        // GET ping
        res = await _client.GetAsync("/ping");
        Assert.Equal(HttpStatusCode.OK, res.StatusCode);
        Assert.Equal("""{"message":"pong"}""", await res.Content.ReadAsStringAsync());
    }
}
