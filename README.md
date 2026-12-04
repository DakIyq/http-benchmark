# Multi-language REST API benchmark

The same small JSON REST API written four times, in Go, Rust, C# and Java, with a containerised harness that load-tests each one under identical conditions and records throughput, latency, CPU and memory.

The full design, including the API contract, store design, parity rules and known divergences, is in [SDD.md](SDD.md).

## Implementations

| Implementation           | Folder                     | Stack                                     | Readme                                       |
|--------------------------|----------------------------|-------------------------------------------|----------------------------------------------|
| Go                       | [golang/](golang/)         | Go 1.26, Gin 1.12                         | [golang/README.md](golang/README.md)         |
| Rust                     | [rustlang/](rustlang/)     | Rust 2024 edition, Axum 0.8, Tokio        | [rustlang/README.md](rustlang/README.md)     |
| .NET                     | [dotnet/](dotnet/)         | .NET 10, ASP.NET Core Minimal APIs        | [dotnet/README.md](dotnet/README.md)         |
| Spring Boot              | [springboot/](springboot/) | Java 21, Spring Boot 4, Web MVC, virtual threads | [springboot/README.md](springboot/README.md) |

Each folder is a standalone project with its own build, tests and `Dockerfile`. They share no code.

## The API

Every implementation serves the same three endpoints on port `8080` (override with `PORT`):

| Method | Path          | Success                    | Errors                            |
|--------|---------------|----------------------------|-----------------------------------|
| GET    | `/ping`       | `200` `{"message":"pong"}` | –                                 |
| GET    | `/items/{id}` | `200` Item                 | `400` invalid id, `404` not found |
| POST   | `/items`      | `201` Item                 | `400` invalid body                |

An item is `{"id": 1, "name": "apple", "price": 1.5}`. The server assigns `id`, `name` is required, and `price` must be `>= 0`. Items live in an in-memory map guarded by a read/write lock, with IDs from an atomic counter. The design is deliberately the same in all four. See [SDD.md §4–5](SDD.md#4-api-contract) for the exact rules.

## Running the benchmark

Everything, including compiling, runs in containers. The host needs only **Podman** or **Docker** with Compose, and a Linux shell (WSL works).

```sh
./benchmark.sh          # build all images, start monitoring, run the full matrix
```

Or step by step:

| Command                  | What it does                                                                  |
|--------------------------|-------------------------------------------------------------------------------|
| `./benchmark.sh build`   | Builds the four server images, running each project's tests during the build |
| `./benchmark.sh up`      | Starts Prometheus, Grafana and a CPU/memory collector                         |
| `./benchmark.sh run`     | Runs the matrix against already-built images                                  |
| `./benchmark.sh down`    | Stops and removes all containers (Prometheus data is kept)                    |

Don't run a bare `compose up`. It would start all four servers at once and they would compete for CPU. The script starts one server at a time.

### How a run works

For every combination of target, scenario and mode, [benchmark.sh](benchmark.sh):

1. Starts a fresh server container, so the store is empty.
2. Pins it to its own CPU cores, if the engine allows it.
3. Warms it up with an unmeasured run: 15 s by default, and 45 s for .NET and Spring Boot so JIT compilation settles.
4. Runs the measured [k6](https://k6.io/) load test from [benchmark/bench.js](benchmark/bench.js) on separate cores.
5. Removes the server container.

| Scenario | Workload                                           |
|----------|----------------------------------------------------|
| `ping`   | `GET /ping`                                        |
| `get`    | `GET /items/1` after seeding one item              |
| `post`   | `POST /items` with `{"name":"apple","price":1.5}`  |
| `mixed`  | 50/50 alternating `GET /items/1` and `POST /items` |

| Mode         | Load                                                            |
|--------------|-----------------------------------------------------------------|
| `saturation` | Fixed number of virtual users (`VUS`) sending as fast as they can; measures maximum throughput |
| `rate`       | Fixed request rate (`RATE` req/s); compares latency and CPU cost at equal load |

### Settings

Pass settings as environment variables, for example `TARGETS="go rust" SCENARIOS=mixed DURATION=60s ./benchmark.sh run`.

| Variable         | Default                     | Meaning                                                     |
|------------------|-----------------------------|-------------------------------------------------------------|
| `TARGETS`        | `go rust dotnet spring`     | Servers to benchmark                                        |
| `SCENARIOS`      | `ping get post mixed`       | Workloads to run                                            |
| `MODES`          | `saturation rate`           | Load modes to run                                           |
| `DURATION`       | `30s`                       | Measured duration per run                                   |
| `WARMUP`         | `15s`                       | Warm-up for Go and Rust                                     |
| `WARMUP_JIT`     | `45s`                       | Warm-up for .NET and Spring Boot                            |
| `VUS`            | `100`                       | Virtual users (concurrent connections)                      |
| `RATE`           | `10000`                     | Target req/s in `rate` mode                                 |
| `SERVER_CPUS`    | `4`                         | CPU limit for the server container                          |
| `LOADGEN_CPUS`   | `2 × SERVER_CPUS`           | CPU limit for k6                                            |
| `SERVER_MEM`     | `1g`                        | Memory limit for the server container                       |
| `RUN_TESTS`      | `true`                      | Run each project's tests during the image build             |
| `ENGINE`         | `auto`                      | `podman` or `docker`; `auto` prefers Podman                 |
| `PIN`            | `auto`                      | CPU pinning: `on`, `off`, or `auto` (on when the cgroup `cpuset` controller is available) |
| `METRICS_SOURCE` | `auto`                      | `cadvisor`, `podman-exporter` or `none`; `auto` picks cAdvisor for Docker and rootful Podman, and podman-exporter for rootless Podman |

With pinning on, the machine needs at least `SERVER_CPUS + LOADGEN_CPUS + 1` cores (13 with the defaults). Cores are split into server, load generator and monitoring sets.

### Results

Each run writes to `benchmark/results/<timestamp>/`. That folder is ignored by git because the numbers depend on the machine.

| File               | Contents                                                       |
|--------------------|----------------------------------------------------------------|
| `summary.csv`      | One row per run; also printed as a table at the end            |
| `environment.txt`  | Engine, kernel, CPU model and every setting used               |
| `runs/<id>.csv`    | The row for a single run                                       |
| `runs/<id>.json`   | That row plus the full k6 metrics                              |
| `compose.log`      | Container start-up output                                      |

Main columns in `summary.csv`: `rps`, `error_pct`, `p50_ms` / `p90_ms` / `p99_ms` / `p999_ms` / `max_ms`, `server_cpu_cores_avg`, `cpu_ms_per_1k_req`, `mem_peak_mib` / `mem_avg_mib`, and `loadgen_cpu_cores_avg`.

Reading the results:

- k6 prints a warning if the load generator used 75% or more of its cores. In that case k6, not the server, may be the bottleneck. Raise `LOADGEN_CPUS` or compare in `rate` mode.
- A `max_ms` over a second usually means a dropped SYN while 100 connections open at once. Use `p999_ms` instead.
- A run fails its threshold if more than 1% of requests error.

### Monitoring

While the stack is up:

- Grafana: <http://localhost:3000>. Anonymous access is enabled, and the benchmark dashboard opens by default.
- Prometheus: <http://localhost:9090>. Data is kept for 30 days in the `prometheus-data` volume.

k6 pushes its metrics to Prometheus while it runs. cAdvisor or podman-exporter supplies per-container CPU and memory through the `bench:*` recording rules in [benchmark/prometheus/rules.yml](benchmark/prometheus/rules.yml). For rootless Docker there is no collector, so the CPU and memory columns stay empty.

Each server's port is also published on localhost for manual testing while it runs: Go `8081`, Rust `8082`, .NET `8083`, Spring Boot `8084`.

## Repository layout

```
.
├── README.md            this file
├── SDD.md               software design document
├── benchmark.sh         benchmark driver
├── compose.yaml         servers, k6, Prometheus, Grafana, collectors
├── benchmark/
│   ├── bench.js         k6 load test shared by all targets
│   ├── prometheus/      scrape config and recording rules
│   ├── grafana/         datasource, dashboard provisioning, dashboard
│   └── results/         run output (git-ignored)
├── golang/              Go implementation
├── rustlang/            Rust implementation
├── dotnet/              .NET implementation
└── springboot/          Spring Boot implementation
```

## Adding an implementation

See [SDD.md §12](SDD.md#12-adding-a-new-implementation). In short: match the API contract and store design, read `PORT`, turn off per-request logging, add an end-to-end test and a README, then add a `Dockerfile` and a service to [compose.yaml](compose.yaml) and its name to `TARGETS`.
