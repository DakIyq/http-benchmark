using System.Text.Json;
using System.Text.Json.Serialization;

// Slim builder: minimal set of ASP.NET Core features (no IIS integration,
// fewer config sources), the recommended starting point for lean APIs.
var builder = WebApplication.CreateSlimBuilder(args);

// Same port convention as the Go, Rust and Spring Boot servers.
var port = Environment.GetEnvironmentVariable("PORT") ?? "8080";
builder.WebHost.UseUrls($"http://0.0.0.0:{port}");

// Compile-time generated JSON serializers: no reflection on the hot path.
builder.Services.ConfigureHttpJsonOptions(o =>
    o.SerializerOptions.TypeInfoResolverChain.Insert(0, AppJsonContext.Default));

builder.Services.AddSingleton<ItemStore>();

var app = builder.Build();

var pong = new MessageBody("pong");

// GET /ping - minimal health check / baseline GET.
app.MapGet("/ping", () => Results.Json(pong, AppJsonContext.Default.MessageBody));

// GET /items/{id} - fetch one item.
app.MapGet("/items/{id}", (string id, ItemStore store) =>
{
    if (!long.TryParse(id, out var parsed))
        return Error(StatusCodes.Status400BadRequest, "invalid id");
    return store.TryGet(parsed, out var item)
        ? Results.Json(item, AppJsonContext.Default.Item)
        : Error(StatusCodes.Status404NotFound, "item not found");
});

// POST /items - create an item from a JSON body.
// The body is deserialized directly from the request stream instead of being
// bound as a parameter, so any Content-Type (or none) is accepted, matching
// Gin's ShouldBindJSON and the Axum / Spring Boot versions.
app.MapPost("/items", async (HttpRequest request, ItemStore store) =>
{
    NewItem? input;
    try
    {
        input = await JsonSerializer.DeserializeAsync(
            request.Body, AppJsonContext.Default.NewItem, request.HttpContext.RequestAborted);
    }
    catch (JsonException e)
    {
        return Error(StatusCodes.Status400BadRequest, e.Message);
    }

    if (string.IsNullOrEmpty(input?.Name))
        return Error(StatusCodes.Status400BadRequest, "name is required");
    var price = input.Price ?? 0;
    if (!(price >= 0))
        return Error(StatusCodes.Status400BadRequest, "price must be >= 0");

    var created = store.Create(input.Name, price);
    return Results.Json(created, AppJsonContext.Default.Item, statusCode: StatusCodes.Status201Created);
});

app.Run();

static IResult Error(int status, string message) =>
    Results.Json(new ErrorBody(message), AppJsonContext.Default.ErrorBody, statusCode: status);

public record Item(long Id, string Name, double Price);

/// <summary>POST body. Nullable so missing fields can be detected (name) or defaulted (price).</summary>
public record NewItem(string? Name, double? Price);

public record MessageBody(string Message);

public record ErrorBody(string Error);

/// <summary>
/// Thread-safe in-memory store, deliberately the same design as the Go, Rust and
/// Spring Boot versions: a map guarded by a read/write lock, with IDs from an
/// atomic counter so the write lock covers only the insert.
/// </summary>
public sealed class ItemStore
{
    private readonly Dictionary<long, Item> _items = new(1024);
    private readonly ReaderWriterLockSlim _lock = new();
    private long _nextId;

    public bool TryGet(long id, out Item item)
    {
        _lock.EnterReadLock();
        try
        {
            return _items.TryGetValue(id, out item!);
        }
        finally
        {
            _lock.ExitReadLock();
        }
    }

    public Item Create(string name, double price)
    {
        var item = new Item(Interlocked.Increment(ref _nextId), name, price);
        _lock.EnterWriteLock();
        try
        {
            _items[item.Id] = item;
        }
        finally
        {
            _lock.ExitWriteLock();
        }
        return item;
    }
}

// camelCase names and case-insensitive reads, like the JSON in the other servers.
[JsonSourceGenerationOptions(JsonSerializerDefaults.Web)]
[JsonSerializable(typeof(Item))]
[JsonSerializable(typeof(NewItem))]
[JsonSerializable(typeof(MessageBody))]
[JsonSerializable(typeof(ErrorBody))]
internal partial class AppJsonContext : JsonSerializerContext;

// Exposes Program to WebApplicationFactory in the test project.
public partial class Program;
