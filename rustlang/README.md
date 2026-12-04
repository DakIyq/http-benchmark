# Rust (Axum) benchmark API

A minimal JSON REST API built with [Axum](https://github.com/tokio-rs/axum) on Tokio, backed by a thread-safe in-memory store. It is the Rust entry in this benchmark workspace and mirrors the behaviour of the Go (Gin) implementation in [../golang](../golang).

## Requirements

- Rust toolchain with support for the 2024 edition (Rust 1.85 or newer)

## Run

```sh
cargo run --release
```

The server binds to `0.0.0.0:8080` by default. Set `PORT` to use a different port.

| Variable | Default | Description       |
|----------|---------|-------------------|
| `PORT`   | `8080`  | Port to listen on |

Build a binary instead:

```sh
cargo build --release
# target/release/rustlang
```

The release profile in [Cargo.toml](Cargo.toml) uses `opt-level = 3`, fat LTO and a single codegen unit, so release builds are slow to compile but give the fastest binary. Use release builds when benchmarking.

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
- The body is parsed as JSON whatever the `Content-Type` header says, matching Gin's `ShouldBindJSON`.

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
cargo test
```

The test in [src/main.rs](src/main.rs) drives the router in-process with `tower::ServiceExt::oneshot`, covering valid and invalid POSTs, malformed JSON, a POST without `Content-Type`, GET hits and misses, an invalid ID, and `/ping`.

This crate has no in-crate benchmarks; measure it with an external HTTP load generator against a release build.

## Implementation notes

- The store is a `std::sync::RwLock<HashMap>` plus an `AtomicI64` for ID generation, so the write lock is held only for the map insert. A std lock is used instead of a Tokio one because the critical sections are tiny and never cross an `.await`.
- `POST /items` takes the raw body as `Bytes` and calls `serde_json` itself instead of using Axum's `Json` extractor, so it does not reject requests that lack `Content-Type: application/json`.
- No logging or tracing middleware is installed, to keep per-request overhead low.
- Data lives only in memory and is lost on restart.
