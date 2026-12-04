# .NET (ASP.NET Core Minimal API) benchmark API

A minimal JSON REST API built with ASP.NET Core Minimal APIs on .NET 10, backed by a thread-safe in-memory store. It is the .NET entry in this benchmark workspace and mirrors the behaviour of the Go, Rust and Spring Boot implementations in the sibling folders.

## Layout

| Path                                       | Contents                                    |
|--------------------------------------------|---------------------------------------------|
| [Benchmark.slnx](Benchmark.slnx)           | Solution file                               |
| [Benchmark/](Benchmark/)                   | The web app (all code is in `Program.cs`)   |
| [Benchmark.Tests/](Benchmark.Tests/)       | xUnit integration tests                     |

## Requirements

- .NET 10 SDK

## Run

```sh
dotnet run --project Benchmark -c Release
```

The server binds to `0.0.0.0:8080` by default. Set `PORT` to use a different port.

| Variable | Default | Description       |
|----------|---------|-------------------|
| `PORT`   | `8080`  | Port to listen on |

The `PORT` variable is read in code and overrides `ASPNETCORE_URLS`. The `http` launch profile sets `ASPNETCORE_ENVIRONMENT=Production`.

Publish a build for benchmarking:

```sh
dotnet publish Benchmark -c Release -o out
dotnet out/Benchmark.dll
```

`out/` is ignored by git.

## API

| Method | Path          | Description                 | Success | Errors                            |
|--------|---------------|-----------------------------|---------|-----------------------------------|
| GET    | `/ping`       | Health check                | `200`   | –                                 |
| GET    | `/items/{id}` | Fetch an item by numeric ID | `200`   | `400` invalid id, `404` not found |
| POST   | `/items`      | Create an item              | `201`   | `400` invalid body                |

Errors are returned as `{"error": "<message>"}`.

### Item

```json
{ "id": 1, "name": "apple", "price": 1.5 }
```

- `name` is required and must not be empty.
- `price` must be `>= 0` (defaults to `0` if omitted).
- `id` is assigned by the server (sequential, starting at 1). Any `id` in the request body is ignored.
- The body is parsed as JSON whatever the `Content-Type` header says, matching the other implementations.
- Property names are camelCase and read case-insensitively.

### Examples

```sh
curl http://localhost:8080/ping
# {"message":"pong"}

curl -X POST http://localhost:8080/items \
  -H "Content-Type: application/json" \
  -d '{"name":"apple","price":1.5}'
# {"id":1,"name":"apple","price":1.5}

curl http://localhost:8080/items/1
# {"id":1,"name":"apple","price":1.5}
```

## Tests

```sh
dotnet test
```

[ApiTests.cs](Benchmark.Tests/ApiTests.cs) hosts the app in-process with `WebApplicationFactory<Program>` and covers valid and invalid POSTs, malformed JSON, a POST without `Content-Type`, GET hits and misses, an invalid ID, and `/ping`.

This solution has no in-repo benchmarks; measure it with an external HTTP load generator against a Release build.

## Implementation notes

- `WebApplication.CreateSlimBuilder` keeps the host minimal (no IIS integration, fewer configuration sources).
- JSON uses a source-generated `JsonSerializerContext`, so serialization does no reflection on the hot path.
- `POST /items` deserializes straight from the request stream instead of binding a parameter, so it does not require `Content-Type: application/json`.
- The store is a `Dictionary` guarded by `ReaderWriterLockSlim`, with IDs from `Interlocked.Increment`, so the write lock covers only the insert. This matches the store design in the other implementations.
- Server GC and invariant globalization are enabled in [Benchmark.csproj](Benchmark/Benchmark.csproj). Default logging is set to `Warning`.
- Data lives only in memory and is lost on restart.
