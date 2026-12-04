// k6 load test shared by all four implementations (SDD §10.2).
//
//   SCENARIO  ping | get | post | mixed      (mixed = 50/50 GET /items/1 and POST /items)
//   MODE      saturation (fixed VUs, max throughput) | rate (fixed request rate)
//   TARGET    service name (go, rust, dotnet, spring), used for labels and the
//             Prometheus CPU/memory lookup
//   BASE_URL  default http://<TARGET>:8080
//   DURATION  default 30s     VUS  default 100     RATE  req/s in rate mode, default 10000
//   PROM_URL  when set, server CPU and memory for the run are read from Prometheus
//   RESULTS_DIR  where <RUN_ID>.json and <RUN_ID>.csv are written; empty = don't write
//
// Run through ./benchmark.sh, which handles warm-up, restarts and the results table.

import http from 'k6/http';
import { sleep } from 'k6';
import exec from 'k6/execution';
import { Gauge } from 'k6/metrics';

const TARGET = __ENV.TARGET || 'unknown';
const BASE_URL = __ENV.BASE_URL || `http://${TARGET}:8080`;
const SCENARIO = __ENV.SCENARIO || 'ping';
const MODE = __ENV.MODE || 'saturation';
const DURATION = __ENV.DURATION || '30s';
const VUS = parseInt(__ENV.VUS || '100', 10);
const RATE = parseInt(__ENV.RATE || '10000', 10);
const PROM_URL = __ENV.PROM_URL || '';
const RESULTS_DIR = __ENV.RESULTS_DIR || '';
const RUN_ID = __ENV.RUN_ID || `${TARGET}-${SCENARIO}-${MODE}`;
const LOADGEN_CPUS = parseFloat(__ENV.LOADGEN_CPUS || '0');

// "1m30s" -> 90. Throughput is divided by the configured duration, not wall time,
// so a slow straggler at the end of the run doesn't deflate req/s.
function parseDuration(s) {
  let total = 0;
  for (const [, n, unit] of s.matchAll(/(\d+(?:\.\d+)?)(ms|h|m|s)/g)) {
    total += parseFloat(n) * { ms: 0.001, s: 1, m: 60, h: 3600 }[unit];
  }
  return total;
}
const DURATION_S = parseDuration(DURATION);

if (!['ping', 'get', 'post', 'mixed'].includes(SCENARIO)) throw new Error(`unknown SCENARIO ${SCENARIO}`);
if (!['saturation', 'rate'].includes(MODE)) throw new Error(`unknown MODE ${MODE}`);

const executor = MODE === 'rate'
  ? { executor: 'constant-arrival-rate', rate: RATE, timeUnit: '1s', duration: DURATION,
      preAllocatedVUs: VUS, maxVUs: VUS * 4 }
  : { executor: 'constant-vus', vus: VUS, duration: DURATION };

// Only the "main" scenario is measured; setup/teardown requests are excluded
// through the {scenario:main} sub-metrics below.
export const options = {
  scenarios: { main: { ...executor, exec: 'main' } },
  discardResponseBodies: true,
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(99)', 'p(99.9)', 'max'],
  setupTimeout: '180s',
  teardownTimeout: '60s',
  tags: { testid: RUN_ID, target: TARGET, workload: SCENARIO, mode: MODE },
  thresholds: {
    'http_req_failed{scenario:main}': ['rate<0.01'],
    'http_req_duration{scenario:main}': ['max>=0'],
    'http_reqs{scenario:main}': ['count>=0'],
  },
};

const ITEM = JSON.stringify({ name: 'apple', price: 1.5 });
const POST_PARAMS = { headers: { 'Content-Type': 'application/json' }, tags: { name: 'POST /items' } };
const GET_PARAMS = { tags: { name: 'GET /items/{id}' } };
const PING_PARAMS = { tags: { name: 'GET /ping' } };

const getItem = () => http.get(`${BASE_URL}/items/1`, GET_PARAMS);
const postItem = () => http.post(`${BASE_URL}/items`, ITEM, POST_PARAMS);

export function main() {
  switch (SCENARIO) {
    case 'ping': http.get(`${BASE_URL}/ping`, PING_PARAMS); break;
    case 'get': getItem(); break;
    case 'post': postItem(); break;
    case 'mixed': (exec.scenario.iterationInTest % 2 === 0 ? getItem : postItem)(); break;
  }
}

// ---- Setup: wait for the server, seed item 1 --------------------------------

export function setup() {
  const deadline = Date.now() + 150000;
  for (;;) {
    const r = http.get(`${BASE_URL}/ping`, { timeout: '2s', tags: { name: 'readiness' } });
    if (r.status === 200) break;
    if (Date.now() > deadline) exec.test.abort(`${BASE_URL} not ready after 150s`);
    sleep(0.5);
  }
  if (SCENARIO === 'get' || SCENARIO === 'mixed') {
    const r = http.post(`${BASE_URL}/items`, ITEM, POST_PARAMS);
    if (r.status !== 201) exec.test.abort(`seeding item failed: HTTP ${r.status}`);
  }
  return { start: Date.now() / 1000 };
}

// ---- Teardown: server CPU and memory for the measured window ----------------

const measuredSeconds = new Gauge('measured_seconds');
const serverCpuSeconds = new Gauge('server_cpu_seconds');
const serverMemPeak = new Gauge('server_mem_peak_bytes');
const serverMemAvg = new Gauge('server_mem_avg_bytes');
const loadgenCpuSeconds = new Gauge('loadgen_cpu_seconds');

function promScalar(expr, time) {
  const url = `${PROM_URL}/api/v1/query?query=${encodeURIComponent(expr)}&time=${time}`;
  const r = http.get(url, { responseType: 'text', tags: { name: 'prometheus' } });
  if (r.status !== 200) return NaN;
  const result = r.json('data.result');
  return result && result.length ? parseFloat(result[0].value[1]) : NaN;
}

export function teardown(data) {
  const end = Date.now() / 1000;
  const seconds = end - data.start;
  measuredSeconds.add(seconds);
  if (!PROM_URL) return;

  sleep(5); // let the last samples be scraped and the recording rules evaluated
  const w = `${Math.max(2, Math.round(seconds))}s`;
  const cpu = (svc) => promScalar(`increase(bench:container_cpu_seconds_total{service="${svc}"}[${w}])`, end);

  const values = {
    cpu: cpu(TARGET),
    memPeak: promScalar(`max_over_time(bench:container_memory_bytes{service="${TARGET}"}[${w}])`, end),
    memAvg: promScalar(`avg_over_time(bench:container_memory_bytes{service="${TARGET}"}[${w}])`, end),
    loadgen: cpu('loadgen'),
  };
  if (Number.isNaN(values.cpu)) console.warn(`no CPU data in Prometheus for service="${TARGET}"; is podman-exporter running?`);
  if (!Number.isNaN(values.cpu)) serverCpuSeconds.add(values.cpu);
  if (!Number.isNaN(values.memPeak)) serverMemPeak.add(values.memPeak);
  if (!Number.isNaN(values.memAvg)) serverMemAvg.add(values.memAvg);
  if (!Number.isNaN(values.loadgen)) loadgenCpuSeconds.add(values.loadgen);
}

// ---- Summary: console table + one CSV row per run ---------------------------

const CSV_COLUMNS = [
  'target', 'scenario', 'mode', 'vus', 'rate_target', 'duration_s', 'requests', 'rps', 'error_pct',
  'p50_ms', 'p90_ms', 'p99_ms', 'p999_ms', 'max_ms', 'dropped_iterations',
  'server_cpu_s', 'server_cpu_cores_avg', 'cpu_ms_per_1k_req', 'mem_peak_mib', 'mem_avg_mib',
  'loadgen_cpu_cores_avg',
];

export function handleSummary(data) {
  const m = data.metrics;
  const val = (name, stat) => (m[name] && m[name].values ? m[name].values[stat] : undefined);
  const num = (x, d = 2) => (x === undefined || Number.isNaN(x) ? '' : Number(x).toFixed(d));

  // `seconds` is the wall-clock window used for CPU and memory (setup end to
  // teardown start); throughput uses the configured scenario duration.
  const seconds = val('measured_seconds', 'value');
  const requests = val('http_reqs{scenario:main}', 'count') || 0;
  const rps = DURATION_S ? requests / DURATION_S : undefined;
  const lat = (s) => val('http_req_duration{scenario:main}', s);
  const cpuS = val('server_cpu_seconds', 'value');
  const loadS = val('loadgen_cpu_seconds', 'value');
  const memPeak = val('server_mem_peak_bytes', 'value');
  const memAvg = val('server_mem_avg_bytes', 'value');
  const MiB = 1024 * 1024;

  const row = {
    target: TARGET, scenario: SCENARIO, mode: MODE, vus: VUS, rate_target: MODE === 'rate' ? RATE : '',
    duration_s: num(seconds, 1), requests, rps: num(rps, 0),
    error_pct: num((val('http_req_failed{scenario:main}', 'rate') || 0) * 100, 3),
    p50_ms: num(lat('med'), 3), p90_ms: num(lat('p(90)'), 3), p99_ms: num(lat('p(99)'), 3),
    p999_ms: num(lat('p(99.9)'), 3), max_ms: num(lat('max'), 3),
    dropped_iterations: val('dropped_iterations', 'count') || 0,
    server_cpu_s: num(cpuS, 2),
    server_cpu_cores_avg: num(cpuS !== undefined && seconds ? cpuS / seconds : undefined, 2),
    cpu_ms_per_1k_req: num(cpuS !== undefined && requests ? (cpuS * 1000 * 1000) / requests : undefined, 2),
    mem_peak_mib: num(memPeak !== undefined ? memPeak / MiB : undefined, 1),
    mem_avg_mib: num(memAvg !== undefined ? memAvg / MiB : undefined, 1),
    loadgen_cpu_cores_avg: num(loadS !== undefined && seconds ? loadS / seconds : undefined, 2),
  };

  const lines = [
    '',
    `  ${RUN_ID}  (${MODE === 'rate' ? `${RATE} req/s target` : `${VUS} VUs`}, ${row.duration_s}s measured)`,
    `  throughput   ${row.rps} req/s   ${requests} requests   ${row.error_pct}% errors   ${row.dropped_iterations} dropped`,
    `  latency ms   p50 ${row.p50_ms}   p90 ${row.p90_ms}   p99 ${row.p99_ms}   p99.9 ${row.p999_ms}   max ${row.max_ms}`,
    `  server       ${row.server_cpu_cores_avg || '?'} cores avg   ${row.cpu_ms_per_1k_req || '?'} CPU-ms per 1k req   ` +
      `${row.mem_peak_mib || '?'} MiB peak   ${row.mem_avg_mib || '?'} MiB avg`,
    `  load gen     ${row.loadgen_cpu_cores_avg || '?'} cores avg`,
  ];
  const lg = parseFloat(row.loadgen_cpu_cores_avg);
  if (LOADGEN_CPUS && lg >= LOADGEN_CPUS * 0.75) {
    lines.push(`  WARNING: the load generator used ${lg} of its ${LOADGEN_CPUS} cores; k6 may be the bottleneck, not the server.`,
               `           Raise LOADGEN_CPUS, or compare servers in MODE=rate instead.`);
  }
  if (row.max_ms && parseFloat(row.max_ms) > 1000) {
    lines.push(`  NOTE: max latency over 1s, usually a dropped SYN while ${VUS} connections open at once; see p99.9 instead.`);
  }
  const out = { stdout: lines.join('\n') + '\n\n' };

  if (RESULTS_DIR) {
    const csvRow = CSV_COLUMNS.map((c) => row[c]).join(',');
    out[`${RESULTS_DIR}/${RUN_ID}.csv`] = `${CSV_COLUMNS.join(',')}\n${csvRow}\n`;
    out[`${RESULTS_DIR}/${RUN_ID}.json`] = JSON.stringify({ row, metrics: data.metrics }, null, 2);
  }
  return out;
}
