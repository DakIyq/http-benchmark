#!/usr/bin/env bash
# Containerised cross-language benchmark (SDD §10.2). Everything, including
# compiling, runs in containers; the host needs only Podman or Docker.
#
#   ./benchmark.sh            build images, start monitoring, run the full matrix
#   ./benchmark.sh build      build (and test) the four images only
#   ./benchmark.sh up         start Prometheus, Grafana and the Podman exporter
#   ./benchmark.sh run        run the matrix against already-built images
#   ./benchmark.sh down       stop and remove all containers (keeps Prometheus data)
#
# Settings (environment variables):
#   TARGETS="go rust dotnet spring"   SCENARIOS="ping get post mixed"   MODES="saturation rate"
#   DURATION=30s  WARMUP=15s  WARMUP_JIT=45s (dotnet, spring)  VUS=100  RATE=10000
#   SERVER_CPUS=4  LOADGEN_CPUS=2*SERVER_CPUS  SERVER_MEM=1g  RUN_TESTS=true
#   ENGINE=auto|podman|docker   PIN=auto|on|off
#   METRICS_SOURCE=auto|cadvisor|podman-exporter|none
#     auto: cAdvisor for Docker and rootful Podman, podman-exporter for rootless Podman
set -euo pipefail
cd "$(dirname "$0")"

TARGETS=${TARGETS:-"go rust dotnet spring"}
SCENARIOS=${SCENARIOS:-"ping get post mixed"}
MODES=${MODES:-"saturation rate"}
DURATION=${DURATION:-30s}
WARMUP=${WARMUP:-15s}
WARMUP_JIT=${WARMUP_JIT:-45s}
VUS=${VUS:-100}
RATE=${RATE:-10000}
SERVER_CPUS=${SERVER_CPUS:-4}
LOADGEN_CPUS=${LOADGEN_CPUS:-$((SERVER_CPUS * 2))}
SERVER_MEM=${SERVER_MEM:-1g}
RUN_TESTS=${RUN_TESTS:-true}
ENGINE=${ENGINE:-auto}
PIN=${PIN:-auto}
METRICS_SOURCE=${METRICS_SOURCE:-auto}
export SERVER_CPUS LOADGEN_CPUS SERVER_MEM RUN_TESTS

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; exit 1; }

# ---- Engine -------------------------------------------------------------------
if [ "$ENGINE" = auto ]; then
  if command -v podman >/dev/null 2>&1; then ENGINE=podman
  elif command -v docker >/dev/null 2>&1; then ENGINE=docker
  else die "neither podman nor docker found"; fi
fi

ROOTLESS=false
if [ "$ENGINE" = podman ]; then
  [ "$(podman info --format '{{.Host.Security.Rootless}}')" = true ] && ROOTLESS=true
  CGROUP_CTRLS=$(podman info --format '{{.Host.CgroupControllers}}')
else
  docker info --format '{{json .SecurityOptions}}' | grep -q rootless && ROOTLESS=true
  if $ROOTLESS; then
    CGROUP_CTRLS=$(cat "/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/cgroup.controllers" 2>/dev/null || true)
  else
    CGROUP_CTRLS=cpuset
  fi
fi

# Files written by k6 into benchmark/results must belong to (or be writable by) you.
if [ "$ENGINE" = docker ] && ! $ROOTLESS; then
  export LOADGEN_USER="$(id -u):$(id -g)"
else
  export LOADGEN_USER=0   # root in a rootless container is your own user
fi

# ---- CPU pinning ----------------------------------------------------------------
# Done with `<engine> update --cpuset-cpus` on running containers, because
# podman-compose 1.0.6 ignores the compose `cpuset` key.
if [ "$PIN" = auto ]; then
  if [[ "$CGROUP_CTRLS" == *cpuset* ]]; then PIN=on; else PIN=off; fi
  if [ "$PIN" = off ]; then
    warn "CPU pinning is off: this $ENGINE cannot set cpusets (rootless without the cpuset controller delegated)."
    warn "Limits still apply through CPU quotas. See benchmark/README.md to enable pinning."
  fi
fi
if [ "$PIN" = on ]; then
  TOTAL=$(nproc)
  NEED=$((SERVER_CPUS + LOADGEN_CPUS + 1))
  [ "$TOTAL" -ge "$NEED" ] || die "pinning needs $NEED cores (server $SERVER_CPUS + load gen $LOADGEN_CPUS + 1 for monitoring), have $TOTAL"
  export SERVER_CPUSET="0-$((SERVER_CPUS - 1))"
  export LOADGEN_CPUSET="$SERVER_CPUS-$((SERVER_CPUS + LOADGEN_CPUS - 1))"
  export MONITOR_CPUSET="$((SERVER_CPUS + LOADGEN_CPUS))-$((TOTAL - 1))"
fi

compose() { "$ENGINE" compose -f compose.yaml "$@"; }

# pin <cpuset> <container>...   (no-op when pinning is off)
pin() {
  [ "$PIN" = on ] || return 0
  local set=$1; shift
  for c in "$@"; do "$ENGINE" update --cpuset-cpus "$set" "$c" >/dev/null || warn "could not pin $c to CPUs $set"; done
}

# Pin the k6 container as soon as it exists; it is started by `compose run`.
pin_loadgen_when_started() {
  [ "$PIN" = on ] || return 0
  for _ in $(seq 100); do
    if "$ENGINE" container exists bench-loadgen 2>/dev/null || "$ENGINE" inspect bench-loadgen >/dev/null 2>&1; then
      pin "$LOADGEN_CPUSET" bench-loadgen; return
    fi
    sleep 0.1
  done
}

# ---- CPU/memory collector ----------------------------------------------------------
#   cadvisor         Docker (rootful), and rootful Podman
#   podman-exporter  rootless Podman (cAdvisor cannot reliably see rootless containers)
#   none             rootless Docker: resource columns stay empty
if [ "$METRICS_SOURCE" = auto ]; then
  if ! $ROOTLESS; then METRICS_SOURCE=cadvisor
  elif [ "$ENGINE" = podman ]; then METRICS_SOURCE=podman-exporter
  else METRICS_SOURCE=none; fi
fi
case $METRICS_SOURCE in cadvisor|podman-exporter|none) ;; *) die "METRICS_SOURCE must be cadvisor, podman-exporter or none" ;; esac

if [ "$ENGINE" = podman ]; then
  export CONTAINER_STORAGE=/var/lib/containers   # mounted into cAdvisor for rootful Podman
  if $ROOTLESS; then
    export PODMAN_SOCKET="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/podman/podman.sock"
  else
    export PODMAN_SOCKET=/run/podman/podman.sock
  fi
else
  export CONTAINER_STORAGE=/var/lib/docker
fi

ensure_podman_socket() {
  [ -S "$PODMAN_SOCKET" ] && return
  log "starting the Podman API socket ($PODMAN_SOCKET)"
  if $ROOTLESS; then systemctl --user start podman.socket 2>/dev/null || true
  else systemctl start podman.socket 2>/dev/null || true; fi
  if [ ! -S "$PODMAN_SOCKET" ]; then
    mkdir -p "$(dirname "$PODMAN_SOCKET")"
    nohup podman system service --time=0 "unix://$PODMAN_SOCKET" >/dev/null 2>&1 &
  fi
  for _ in $(seq 50); do [ -S "$PODMAN_SOCKET" ] && return; sleep 0.1; done
  die "Podman socket did not appear at $PODMAN_SOCKET"
}

# ---- Steps ----------------------------------------------------------------------
cmd_build() {
  log "building images for: $TARGETS (RUN_TESTS=$RUN_TESTS)"
  # Built one at a time so the builds don't compete for memory.
  for t in $TARGETS; do compose build "$t"; done
}

cmd_up() {
  local services=(prometheus grafana)
  case $METRICS_SOURCE in
    cadvisor)
      # rootful Podman: cAdvisor finds containers through the Podman API socket
      [ "$ENGINE" = podman ] && ensure_podman_socket
      services+=(cadvisor) ;;
    podman-exporter)
      ensure_podman_socket
      services+=(podman-exporter) ;;
  esac
  # Remove the collector that isn't wanted, in case an earlier run used the other one.
  for other in cadvisor podman-exporter; do
    [ "$other" = "$METRICS_SOURCE" ] || "$ENGINE" rm -f "bench-$other" >/dev/null 2>&1 || true
  done
  log "starting monitoring: ${services[*]} (engine $ENGINE, rootless=$ROOTLESS)"
  compose up -d "${services[@]}"
  local containers=(); for s in "${services[@]}"; do containers+=("bench-$s"); done
  pin "${MONITOR_CPUSET:-}" "${containers[@]}"
  for _ in $(seq 60); do
    "$ENGINE" exec bench-prometheus wget -qO- http://localhost:9090/-/ready >/dev/null 2>&1 && break
    sleep 1
  done
  [ "$METRICS_SOURCE" != none ] || warn "no CPU/memory collector for rootless Docker; those columns will be empty (try METRICS_SOURCE=cadvisor)."
  log "Grafana: http://localhost:3000   Prometheus: http://localhost:9090"
}

cmd_down() {
  compose down
}

# run_k6 <target> <scenario> <mode> <duration> <run id> <results dir or ""> <measure: true|false>
run_k6() {
  local t=$1 s=$2 m=$3 dur=$4 id=$5 dir=$6 measure=$7
  local prom="" output=()
  if $measure && [ "$METRICS_SOURCE" != none ]; then prom=http://prometheus:9090; fi
  if $measure; then output=(-o experimental-prometheus-rw); fi
  # k6 waits for the server in setup(), so it is pinned before measuring starts.
  pin_loadgen_when_started &
  compose run --rm -T --name bench-loadgen \
    -e TARGET="$t" -e SCENARIO="$s" -e MODE="$m" -e DURATION="$dur" \
    -e VUS="$VUS" -e RATE="$RATE" -e RUN_ID="$id" -e RESULTS_DIR="$dir" \
    -e PROM_URL="$prom" -e LOADGEN_CPUS="$LOADGEN_CPUS" \
    k6 run --quiet --no-color "${output[@]}" /benchmark/bench.js 2>&1 | quiet_compose
  return "${PIPESTATUS[0]}"
}

# Drop podman-compose / docker compose chatter and known-harmless k6 notices.
quiet_compose() {
  # (podman-compose prefixes some lines with ANSI colour codes, so patterns aren't anchored)
  grep --line-buffered -vE "podman-compose version|using podman version|exit code: [0-9]+\$|\*\* (excluding|skipping)|>>>> Executing external compose provider|^\['podman'|^podman run --name=bench-loadgen|experimental-prometheus-rw output has been deprecated|^\s*\$" || true
}

cmd_run() {
  local stamp; stamp=$(date +%Y%m%d-%H%M%S)
  local out="benchmark/results/$stamp"   # same path inside the k6 container (/benchmark/...)
  mkdir -p "$out/runs"
  {
    echo "date=$(date -Is)"; echo "engine=$ENGINE $("$ENGINE" --version | head -1)"; echo "rootless=$ROOTLESS pin=$PIN metrics=$METRICS_SOURCE"
    echo "kernel=$(uname -r)"; echo "cpu=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | xargs) x$(nproc)"
    echo "server_cpus=$SERVER_CPUS server_cpuset=${SERVER_CPUSET:-} server_mem=$SERVER_MEM"
    echo "loadgen_cpus=$LOADGEN_CPUS loadgen_cpuset=${LOADGEN_CPUSET:-}"
    echo "duration=$DURATION warmup=$WARMUP warmup_jit=$WARMUP_JIT vus=$VUS rate=$RATE"
  } > "$out/environment.txt"

  for t in $TARGETS; do
    local warm=$WARMUP
    case $t in dotnet|spring) warm=$WARMUP_JIT ;; esac
    for s in $SCENARIOS; do
      for m in $MODES; do
        local id="$t-$s-$m"
        log "$id: fresh server, warm-up $warm, measure $DURATION"
        "$ENGINE" rm -f "bench-$t" >/dev/null 2>&1 || true   # restart = empty store (SDD §10.2 step 5)
        compose up -d "$t" >>"$out/compose.log" 2>&1 || { warn "$id: could not start $t (see $out/compose.log)"; continue; }
        pin "${SERVER_CPUSET:-}" "bench-$t"
        run_k6 "$t" "$s" saturation "$warm" "$id-warmup" "" false >/dev/null || warn "$id: warm-up failed"
        run_k6 "$t" "$s" "$m" "$DURATION" "$id" "/$out/runs" true || warn "$id: thresholds failed (errors above 1%?)"
        "$ENGINE" rm -f "bench-$t" >/dev/null 2>&1 || true
      done
    done
  done

  awk 'FNR == 1 && NR != 1 { next } { print }' "$out"/runs/*.csv > "$out/summary.csv"
  log "results: $out/summary.csv"
  column -s, -t < "$out/summary.csv" | cut -c1-220
}

case "${1:-all}" in
  build) cmd_build ;;
  up)    cmd_up ;;
  run)   cmd_run ;;
  down)  cmd_down ;;
  all)   cmd_build; cmd_up; cmd_run ;;
  *)     die "usage: $0 [build|up|run|down|all]" ;;
esac
