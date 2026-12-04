# Go (Gin) benchmark API

A minimal JSON REST API built with [Gin](https://github.com/gin-gonic/gin) and a thread-safe in-memory store. It serves as the Go entry in this benchmark workspace.

## Requirements

- Go 1.26.5 or newer (see [go.mod](go.mod))

## Run

```sh
go run .
```

The server listens on `:8080` by default.

| Variable   | Default   | Description                                                     |
|------------|-----------|-----------------------------------------------------------------|
| `PORT`     | `8080`    | Port to listen on                                               |
| `GIN_MODE` | `release` | Gin mode (`debug`, `release`, `test`); release mode if unset    |

Build a binary instead:

```sh
go build -o server .
```

## API

| Method | Path          | Description                  | Success | Errors                      |
|--------|---------------|------------------------------|---------|-----------------------------|
| GET    | `/ping`       | Health check                 | `200`   | –                           |
| GET    | `/items/:id`  | Fetch an item by numeric ID  | `200`   | `400` invalid id, `404` not found |
| POST   | `/items`      | Create an item               | `201`   | `400` invalid body          |

### Item

```json
{ "id": 1, "name": "apple", "price": 1.5 }
```

- `name` is required.
- `price` must be `>= 0`.
- `id` is assigned by the server (sequential, starting at 1). Any `id` in the request body is ignored.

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

## Tests and benchmarks

```sh
go test ./...                      # functional test
go test -bench . -benchmem -run ^$ # benchmarks only
```

| Benchmark                  | What it measures                                  |
|----------------------------|---------------------------------------------------|
| `BenchmarkPing`            | Baseline GET `/ping`                              |
| `BenchmarkGetItem`         | GET `/items/1` against a pre-seeded store         |
| `BenchmarkPostItem`        | POST `/items` with a JSON body                    |
| `BenchmarkParallelGetPost` | Alternating GET/POST across parallel goroutines   |

Benchmarks call the router directly through `httptest`, so they measure routing, binding and JSON encoding without network overhead.

## Implementation notes

- `gin.New()` with only the `Recovery` middleware: the default request logger is left out because writing a log line per request would dominate the benchmark cost.
- The store uses a `sync.RWMutex` for the map and an `atomic.Int64` for ID generation, so the write lock is held only for the map insert.
- Data lives only in memory and is lost on restart.
