# Software Design Document: Multi-Language REST API Benchmark

| Field        | Value                                    |
|--------------|------------------------------------------|
| Document     | Software Design Document (SDD)           |
| System       | REST API benchmark workspace             |
| Version      | 1.1                                      |
| Date         | 2026-12-04                               |
| Status       | Draft. Describes the code as it is now.  |

---

## 1. Introduction

### 1.1 Purpose

This document describes the design of the benchmark workspace: four implementations of one small JSON REST API, each written in a different language and framework. The implementations are built to behave the same way so their runtime performance can be compared fairly.

The document is for engineers who maintain the implementations, add a new one, or run and read the benchmarks.

### 1.2 Scope

In scope:

- The shared API contract (endpoints, payloads, status codes, validation).
- The internal design of each implementation (routing, JSON handling, storage, concurrency).
- Configuration, build, test, and benchmark procedures.
- Known differences between implementations that could skew results.

Out of scope:

- Persistence, authentication, TLS, observability, and deployment. The services are benchmark subjects, not production systems.

### 1.3 Definitions

| Term                | Meaning                                                                 |
|---------------------|-------------------------------------------------------------------------|
| Implementation      | One of the four servers (Go, Rust, .NET, Spring Boot).                  |
| Contract            | The externally visible API behaviour every implementation must match.   |
| Store               | The in-memory, thread-safe item map inside each implementation.         |
| Hot path            | Code that runs on every request and therefore dominates benchmark cost. |
| Parity              | Two implementations returning the same status and body for one request. |

### 1.4 References

| Implementation | Folder                         | Readme                                         |
|----------------|--------------------------------|------------------------------------------------|
| Go (Gin)       | [golang/](golang/)             | [golang/README.md](golang/README.md)           |
| Rust (Axum)    | [rustlang/](rustlang/)         | [rustlang/README.md](rustlang/README.md)       |
| .NET (ASP.NET) | [dotnet/](dotnet/)             | [dotnet/README.md](dotnet/README.md)           |
| Spring Boot    | [springboot/](springboot/)     | [springboot/README.md](springboot/README.md)   |

---

## 2. System overview

Each implementation is a standalone HTTP server with three endpoints and an in-memory item store. The implementations share no code and no state. A benchmark run starts one implementation, points an HTTP load generator at it, and records throughput and latency.

```
                    ┌──────────────────────────┐
   Load generator   │  Implementation (1 of 4) │
   (external) ────► │                          │
     HTTP/1.1       │  Router                  │
     :8080          │   ├─ GET  /ping          │
                    │   ├─ GET  /items/{id} ───┼──► Store.get(id)   (read lock)
                    │   └─ POST /items ────────┼──► Store.create()  (atomic id + write lock)
                    │                          │
                    │  Store: map<int64, Item> │
                    └──────────────────────────┘
```

### 2.1 Design goals

1. **Behavioural parity.** The same request gets the same status code and response shape on every implementation.
2. **Structural parity.** The store uses the same concurrency design everywhere, so the benchmark compares runtimes and frameworks, not data structures.
3. **Idiomatic, tuned defaults.** Each implementation uses its framework's recommended lean setup and removes per-request overhead that is not part of the work being measured (for example, request logging).
4. **Minimal surface.** Three endpoints cover a constant response, a keyed read, and a validated write.

---

## 3. Technology stack

| Aspect            | Go                       | Rust                          | .NET                                 | Spring Boot                          |
|-------------------|--------------------------|-------------------------------|--------------------------------------|--------------------------------------|
| Language version  | Go 1.26.5                | Rust, 2024 edition            | C#, .NET 10 (`net10.0`)              | Java 21                              |
| Web framework     | Gin 1.12.0               | Axum 0.8                      | ASP.NET Core Minimal APIs            | Spring Boot 4.0.0, Spring Web MVC    |
| Runtime / server  | `net/http`               | Tokio (multi-thread) + Hyper  | Kestrel                              | Embedded Tomcat                      |
| JSON library      | Gin JSON binding         | `serde` / `serde_json`        | `System.Text.Json`, source-generated | Jackson 3 (`tools.jackson`)          |
| Request model     | Goroutine per connection | Async tasks on a thread pool  | Async on the .NET thread pool        | Virtual thread per request           |
| Test framework    | `testing` + `httptest`   | `#[tokio::test]` + `tower`    | xUnit + `WebApplicationFactory`      | JUnit 5 + `@SpringBootTest`          |
| Entry point       | [main.go](golang/main.go) | [main.rs](rustlang/src/main.rs) | [Program.cs](dotnet/Benchmark/Program.cs) | [Application.java](springboot/src/main/java/com/benchmark/Application.java) |

---

## 4. API contract

All implementations must satisfy this section. A change to the contract must be made in all four implementations and their tests.

### 4.1 General rules

- Requests and responses use JSON with camelCase property names.
- Error responses always have the body `{"error": "<message>"}`.
- `POST /items` parses the body as JSON **whatever the `Content-Type` header says**, including when it is missing. This matches Gin's `ShouldBindJSON` and is the reference behaviour.
- Unknown request properties, including `id`, are ignored.

### 4.2 Endpoints

| Method | Path          | Purpose                       | Success                  | Errors                                         |
|--------|---------------|-------------------------------|--------------------------|------------------------------------------------|
| GET    | `/ping`       | Health check, baseline GET    | `200` `{"message":"pong"}` | none                                         |
| GET    | `/items/{id}` | Fetch one item by numeric ID  | `200` Item               | `400` `invalid id`, `404` `item not found`     |
| POST   | `/items`      | Create an item                | `201` Item               | `400` malformed JSON or failed validation      |

### 4.3 Item resource

```json
{ "id": 1, "name": "apple", "price": 1.5 }
```

| Field   | Type             | Set by  | Rules                                                     |
|---------|------------------|---------|-----------------------------------------------------------|
| `id`    | 64-bit integer   | Server  | Sequential, starts at 1, unique for the process lifetime. |
| `name`  | string           | Client  | Required and not empty.                                   |
| `price` | 64-bit float     | Client  | Must be `>= 0`. Defaults to `0` if omitted.               |

### 4.4 Validation order for `POST /items`

1. Parse the body as JSON. Failure → `400`, message from the JSON parser.
2. `name` missing, `null`, or empty → `400`.
3. `price` below `0` → `400`.
4. Otherwise assign an ID, store the item, and return `201` with the stored item.

Status codes and the `error` key are part of the contract. The text of parser error messages is **not**; each framework produces its own.

### 4.5 Path parameter `id`

The path segment is parsed as a signed 64-bit integer. Anything that fails to parse returns `400 invalid id`. A valid integer that is not in the store, including zero and negative numbers, returns `404 item not found`.

---

## 5. Data design

### 5.1 Store

Every implementation uses the same store design:

| Element        | Design                                                              |
|----------------|---------------------------------------------------------------------|
| Container      | Hash map from 64-bit ID to Item, initial capacity 1024.             |
| Read path      | Take a shared (read) lock, look up the ID, release.                 |
| Write path     | Get the next ID from an atomic counter, then take the exclusive (write) lock only for the insert. |
| ID generation  | Atomic increment, so the write lock never covers ID allocation.     |
| Lifetime       | Process memory only. All data is lost on restart.                   |
| Eviction       | None. The map grows without bound under a write-heavy load.         |

| Implementation | Map                       | Lock                       | Counter                     |
|----------------|---------------------------|----------------------------|-----------------------------|
| Go             | `map[int64]Item`          | `sync.RWMutex`             | `atomic.Int64`              |
| Rust           | `HashMap<i64, Item>`      | `std::sync::RwLock`        | `AtomicI64` (`Relaxed`)     |
| .NET           | `Dictionary<long, Item>`  | `ReaderWriterLockSlim`     | `Interlocked.Increment`     |
| Spring Boot    | `HashMap<Long, Item>`     | `ReentrantReadWriteLock`   | `AtomicLong`                |

### 5.2 Consequences of the design

- Because the ID is allocated before the write lock is taken, inserts can land in the map in a different order from their IDs. A client cannot see this, since each `POST` returns only its own item.
- Rust uses a standard (blocking) `RwLock` rather than Tokio's async lock. This is safe because the critical sections are tiny and never span an `.await`.
- Item values are immutable once stored (Go value copies, Rust clones on read, C# and Java records), so readers never see a half-written item.

---

## 6. Component design per implementation

### 6.1 Go (Gin): [golang/main.go](golang/main.go)

- `setupRouter(store)` builds the router so tests and benchmarks can use it without a network listener.
- Uses `gin.New()` plus only the `Recovery` middleware. The default `Logger` middleware is left out because a log line per request would dominate the cost.
- Gin runs in release mode unless `GIN_MODE` is set.
- Validation uses struct tags: `binding:"required"` on `name` and `binding:"gte=0"` on `price`.

### 6.2 Rust (Axum): [rustlang/src/main.rs](rustlang/src/main.rs)

- `app(store)` builds the `Router`, with the store shared as `Arc<Store>` state.
- `POST /items` takes the raw `Bytes` body and calls `serde_json::from_slice` itself. Axum's `Json` extractor would reject requests without `Content-Type: application/json` and break parity.
- Validation is done by hand after deserialisation. `NewItem` uses `#[serde(default)]` so missing fields become `""` and `0.0`.
- No tracing or logging middleware is installed.
- The release profile uses `opt-level = 3`, fat LTO and one codegen unit.

### 6.3 .NET (ASP.NET Core Minimal API): [dotnet/Benchmark/Program.cs](dotnet/Benchmark/Program.cs)

- `WebApplication.CreateSlimBuilder` keeps the host minimal.
- JSON uses a source-generated `AppJsonContext` with web defaults (camelCase, case-insensitive reads), so there is no reflection on the hot path.
- `POST /items` deserialises from the request stream directly instead of binding a parameter, which keeps the `Content-Type` behaviour in line with the contract.
- `NewItem` has nullable fields so a missing `name` can be detected and a missing `price` can default to `0`.
- `ItemStore` is registered as a singleton.
- Server GC and invariant globalisation are enabled in [Benchmark.csproj](dotnet/Benchmark/Benchmark.csproj).
- `public partial class Program` exposes the app to `WebApplicationFactory` in the tests.

### 6.4 Spring Boot (Web MVC): [springboot/src/main/java/com/benchmark/](springboot/src/main/java/com/benchmark/)

- [ItemController.java](springboot/src/main/java/com/benchmark/ItemController.java) handles the three routes. [ItemStore.java](springboot/src/main/java/com/benchmark/ItemStore.java) is a Spring `@Component`.
- `POST /items` takes the body as `byte[]` and parses it with the injected Jackson `JsonMapper`, rather than binding `@RequestBody NewItem`, to keep the `Content-Type` behaviour in line with the contract. An empty body returns `400 request body is empty`.
- `NewItem.price` is a boxed `Double` so a missing value reads as `null` and defaults to `0`.
- [application.properties](springboot/src/main/resources/application.properties) enables virtual threads (`spring.threads.virtual.enabled=true`), turns off the banner, and sets root logging to `WARN`.

---

## 7. Concurrency model

| Implementation | How requests run                                                  | Effect on the store                            |
|----------------|-------------------------------------------------------------------|------------------------------------------------|
| Go             | One goroutine per connection, scheduled across OS threads.        | Store locks are held briefly; contention appears only under heavy write load. |
| Rust           | Tokio multi-threaded work-stealing runtime.                       | Blocking `RwLock` is fine because no lock is held across an `.await`. |
| .NET           | Kestrel async I/O on the .NET thread pool.                        | `ReaderWriterLockSlim` is held only for the lookup or insert. |
| Spring Boot    | Tomcat with one virtual thread per request (Java 21).             | `ReentrantReadWriteLock` does not pin carrier threads the way `synchronized` could on older JDKs. |

---

## 8. Configuration

| Setting               | Go                  | Rust          | .NET                   | Spring Boot                  |
|-----------------------|---------------------|---------------|------------------------|------------------------------|
| Port                  | `PORT`, default `8080` | `PORT`, default `8080` | `PORT`, default `8080` (overrides `ASPNETCORE_URLS`) | `PORT`, default `8080` (`server.port=${PORT:8080}`) |
| Bind address          | All interfaces      | `0.0.0.0`     | `0.0.0.0`              | All interfaces (Tomcat default) |
| Framework mode        | `GIN_MODE`, default `release` | n/a  | `ASPNETCORE_ENVIRONMENT` | Spring profiles (unused)   |
| Per-request logging   | Off                 | Off           | `Warning` level        | `WARN` level                 |

---

## 9. Build, run and test

In this workspace, Go, Rust, .NET and Maven commands are run inside WSL, with the workspace mounted at `/mnt/x/Development/Workspace/benchmark`.

| Implementation | Run (release)                                  | Build artifact                                   | Test                    |
|----------------|------------------------------------------------|--------------------------------------------------|-------------------------|
| Go             | `go run .`                                     | `go build -o server .`                           | `go test ./...`         |
| Rust           | `cargo run --release`                          | `cargo build --release` → `target/release/rustlang` | `cargo test`         |
| .NET           | `dotnet run --project Benchmark -c Release`    | `dotnet publish Benchmark -c Release -o out`     | `dotnet test`           |
| Spring Boot    | `mvn spring-boot:run`                          | `mvn package` → `target/springboot-0.1.0.jar`    | `mvn test`              |

### 9.1 Functional test coverage

Every implementation has one end-to-end test covering the contract. Rust, .NET and Spring Boot cover the full matrix below. Go covers a subset.

| Case                                  | Go | Rust | .NET | Spring |
|---------------------------------------|:--:|:----:|:----:|:------:|
| Valid POST → 201, `id` = 1            | ✓  | ✓    | ✓    | ✓      |
| POST missing `name` → 400             | ✓  | ✓    | ✓    | ✓      |
| POST malformed JSON → 400             |    | ✓    | ✓    | ✓      |
| POST without `Content-Type` → 201     |    | ✓    | ✓    | ✓      |
| GET existing item → 200               | ✓  | ✓    | ✓    | ✓      |
| GET missing item → 404                | ✓  | ✓    | ✓    | ✓      |
| GET non-numeric ID → 400              |    | ✓    | ✓    | ✓      |
| GET `/ping` → 200 `pong`              | ✓  | ✓    | ✓    | ✓      |

Test harnesses: Go uses `httptest` against the router; Rust uses `tower::ServiceExt::oneshot`; .NET uses `WebApplicationFactory` in-process; Spring Boot starts the real server on a random port and calls it over HTTP.

---

## 10. Benchmark methodology

### 10.1 What exists

Only Go has in-repo micro-benchmarks, in [golang/main_test.go](golang/main_test.go). They call the router through `httptest`, so they measure routing, binding and JSON encoding with no network cost:

| Benchmark                  | Workload                                        |
|----------------------------|-------------------------------------------------|
| `BenchmarkPing`            | GET `/ping`                                     |
| `BenchmarkGetItem`         | GET `/items/1` against a pre-seeded store       |
| `BenchmarkPostItem`        | POST `/items`                                   |
| `BenchmarkParallelGetPost` | Alternating GET and POST across goroutines      |

Run with `go test -bench . -benchmem -run ^$`. These numbers are **not comparable** with the other languages, which have no equivalent in-process benchmarks.

### 10.2 Cross-language comparison (recommended procedure)

Cross-language numbers must come from an external HTTP load generator (for example `wrk`, `oha` or `k6`) against release builds. The repository does not include a harness for this yet. Recommended procedure:

1. Build each implementation in release mode (§9).
2. Run one server at a time on the same machine, with the load generator on a separate machine or on CPU cores pinned apart from the server.
3. Warm up each server before measuring, and allow extra warm-up for .NET and the JVM so JIT compilation settles.
4. Run the same scenarios for each server, mirroring the Go micro-benchmarks:
   - `GET /ping`
   - `GET /items/1` after seeding one item
   - `POST /items` with `{"name":"apple","price":1.5}`
   - A mixed 50/50 GET/POST load
5. Restart the server between scenarios. The store never shrinks, so long write-heavy runs raise memory use and GC pressure over time.
6. Record requests per second, p50/p99/p99.9 latency, peak memory (RSS), and CPU use. Report the hardware, OS, runtime versions, connection count and duration.

---

## 11. Known gaps and divergences

| # | Item                                                                                                  | Impact                                     | Suggested action                                         |
|---|-------------------------------------------------------------------------------------------------------|--------------------------------------------|----------------------------------------------------------|
| 1 | Go's test lacks the malformed JSON, missing `Content-Type`, and invalid ID cases.                     | Parity on those cases is not checked for Go. | Add the three cases to `TestGetAndPost`.               |
| 2 | No cross-language load-test harness in the repo.                                                      | Results are not reproducible from the repo alone. | Add a script that runs §10.2 for all four servers. |
| 3 | Parser error messages differ between frameworks; Spring Boot also has its own message for an empty body. | Response bodies differ slightly in size on error paths. | Acceptable; the contract fixes only status and key. |
| 4 | `.NET`'s `long.TryParse` accepts leading and trailing whitespace in the ID (for example `/items/%201`); the other parsers reject it. | Edge-case status difference (`200` instead of `400`). | Use `NumberStyles.AllowLeadingSign` with `CultureInfo.InvariantCulture` if strict parity is needed. |
| 5 | Go uses Gin's validator, so its validation error messages are validator output rather than `name is required`. | Error message text differs.                | Acceptable under §4.4.                                   |
| 6 | Store growth is unbounded.                                                                            | Long POST benchmarks measure growing memory as well as request handling. | Restart between runs (§10.2). |

---

## 12. Adding a new implementation

1. Create a top-level folder named after the language (for example `python/`).
2. Implement the three endpoints exactly as in §4, including the `Content-Type`-independent body parsing.
3. Implement the store as in §5: a hash map with a read/write lock and an atomic ID counter, with the write lock covering only the insert.
4. Read the port from `PORT`, default `8080`, and bind to all interfaces.
5. Turn off per-request logging and use the framework's leanest production setup.
6. Add an end-to-end test that covers every row of the table in §9.1.
7. Add a README with the same sections as the existing ones: Requirements, Run, API, Tests, Implementation notes.
8. Add the implementation to the tables in §1.4, §3, §5.1, §7, §8 and §9 of this document.
