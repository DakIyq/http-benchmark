# Spring Boot benchmark API

A minimal JSON REST API built with Spring Boot 4 (Spring Web MVC on embedded Tomcat) and Java 21, backed by a thread-safe in-memory store. It is the Java entry in this benchmark workspace and mirrors the behaviour of the Go, Rust and .NET implementations in the sibling folders.

## Requirements

- JDK 21 or newer
- Maven 3.9+ (the project has no Maven wrapper)

## Run

```sh
mvn spring-boot:run
```

The server listens on port `8080` by default. Set `PORT` to use a different port.

| Variable | Default | Description       |
|----------|---------|-------------------|
| `PORT`   | `8080`  | Port to listen on |

Build an executable jar for benchmarking:

```sh
mvn package
java -jar target/springboot-0.1.0.jar
```

`mvn package` also runs the tests; add `-DskipTests` to skip them.

## API

| Method | Path          | Description                 | Success | Errors                            |
|--------|---------------|-----------------------------|---------|-----------------------------------|
| GET    | `/ping`       | Health check                | `200`   | –                                 |
| GET    | `/items/{id}` | Fetch an item by numeric ID | `200`   | `400` invalid id, `404` not found |
| POST   | `/items`      | Create an item              | `201`   | `400` invalid or empty body       |

Errors are returned as `{"error": "<message>"}`.

### Item

```json
{ "id": 1, "name": "apple", "price": 1.5 }
```

- `name` is required and must not be empty.
- `price` must be `>= 0` (defaults to `0` if omitted).
- `id` is assigned by the server (sequential, starting at 1). Any `id` in the request body is ignored.
- The body is parsed as JSON whatever the `Content-Type` header says, matching the other implementations.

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
mvn test
```

[ApplicationTests.java](src/test/java/com/benchmark/ApplicationTests.java) starts the real server on a random port and calls it over HTTP. It covers valid and invalid POSTs, malformed JSON, a POST without `Content-Type`, GET hits and misses, an invalid ID, and `/ping`.

This project has no in-repo benchmarks; measure it with an external HTTP load generator against the packaged jar.

## Code

| File | Purpose |
|------|---------|
| [Application.java](src/main/java/com/benchmark/Application.java) | Entry point; logs the port once the server is up |
| [ItemController.java](src/main/java/com/benchmark/ItemController.java) | The three endpoints |
| [ItemStore.java](src/main/java/com/benchmark/ItemStore.java) | In-memory store |
| [application.properties](src/main/resources/application.properties) | Port, virtual threads, logging |

## Implementation notes

- Requests run on virtual threads (`spring.threads.virtual.enabled=true`), the closest Java equivalent to goroutines.
- `POST /items` takes the body as raw bytes and parses it with Jackson itself instead of binding `@RequestBody NewItem`, so it does not require `Content-Type: application/json`.
- The store is a `HashMap` guarded by a `ReentrantReadWriteLock`, with IDs from an `AtomicLong`, so the write lock covers only the insert. This matches the store design in the other implementations.
- The startup banner is off and root logging is at `WARN`, to keep logging out of the hot path.
- Data lives only in memory and is lost on restart.
