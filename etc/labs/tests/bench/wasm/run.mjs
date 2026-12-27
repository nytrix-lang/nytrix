#!/usr/bin/env node
// etc/labs/tests/bench/wasm/run.mjs — honest freestanding wasm32 duel (Nytrix vs C).
//
// Methodology, deterministic fixture generators, FNV-1a fold, and anti-cheat
// gates adapted from Blood (https://github.com/anomalyco/blood, MIT License).
//
// Fixtures live under etc/assets/dict/corpus/wasm/ and are verified against
// etc/assets/dict/corpus/wasm/SHA256SUMS on every run.
//
// Hard anti-cheat gates (any violation exits non-zero and prints no table):
//   1. Every fixture matches its pinned SHA-256 and byte length.
//   2. Zero host imports on both modules (WebAssembly.Module.imports === 0).
//   3. Zero `name` custom sections on both modules (stripped).
//   4. Both modules export memory, alloc, free, and all six kernels.
//   5. The two executed binaries have distinct SHA-256 digests.
//   6. Single-pass payload checksums match each other AND expected.tsv.
//   7. Every warmup and timed sample checksum matches the recomputed BigInt fold.
//   8. ABBA interleaving (ny, c, c, ny), warmups, >= min-ms per sample.
//   9. Independent 10x liveness check per module: T(10*iters)/T(iters) in [8.5, 11.5].
//  10. Exact executed binary sizes: raw bytes and `gzip -9 -n`.

import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { gzipSync } from 'node:zlib';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = resolve(HERE, '../../../../..');
const DEFAULT_FIXTURES = join(REPO_ROOT, 'etc/assets/dict/corpus/wasm');
const DEFAULT_EXPECTED = join(HERE, 'expected.tsv');

const P = 0x100000001b3n;
const MASK = (1n << 64n) - 1n;
const u64 = (v) => BigInt.asUintN(64, BigInt(v));
const now = () => performance.now();

const NEEDLES = [
  'GET /api/v1/users', 'POST /api/v1/orders', '401 Unauthorized', '500 Internal Server Error',
  'timeout after', 'connection reset', 'cache miss', 'TLS handshake', 'rate limit',
  'permission denied', 'not found', 'invalid token', 'cold start', 'queue depth', 'heap grow',
  'checksum mismatch',
];
const LEVELS = ['info', 'warn', 'error', 'debug'];
const FILLER = ['amber', 'birch', 'cedar', 'dune', 'ember', 'fern', 'gale', 'harbor', 'iris', 'juno'];

const CSV_ROWS = 18000;
const NDJSON_ROWS = 64000;
const REGEX_LINES = 50609;

function buildText(gen) {
  const lines = [...gen()];
  let n = 0;
  for (const s of lines) n += s.length;
  const buf = Buffer.allocUnsafe(n);
  let off = 0;
  for (const s of lines) {
    buf.write(s, off, 'latin1');
    off += s.length;
  }
  return buf;
}

function* csvLines() {
  yield 'id,name,city,note,amount\r\n';
  for (let i = 0; i < CSV_ROWS; i++) {
    const d2 = String(i % 100).padStart(2, '0');
    yield `${i},"name, ${i % 997}","say ""hi"" ${i % 13}",note-${i % 250},${i % 1000}.${d2}\r\n`;
  }
}

function* regexLines() {
  for (let i = 0; i < REGEX_LINES; i++) {
    const mm = String(i % 60).padStart(2, '0');
    const ss = String((i * 7) % 60).padStart(2, '0');
    const ms = String((i * 13) % 1000).padStart(3, '0');
    const level = LEVELS[i % 4];
    const fill = `${FILLER[i % 10]} ${FILLER[(i * 3) % 10]} ${FILLER[(i * 7) % 10]} ${FILLER[(i * 11) % 10]}`;
    const hit = i % 37 === 0 ? `${NEEDLES[(i / 37) % 16]} ` : '';
    yield `2026-12-09T10:${mm}:${ss}.${ms}Z level=${level} svc=api-${i % 17} msg=${fill} ${hit}dur=${i % 500}ms id=${i}\n`;
  }
}

function* ndjsonLines() {
  for (let i = 0; i < NDJSON_ROWS; i++) {
    const level = LEVELS[i % 4];
    const msg = `${FILLER[i % 10]} ${FILLER[(i * 3) % 10]} ${FILLER[(i * 7) % 10]} ${FILLER[(i * 11) % 10]} ${FILLER[(i * 13) % 10]} #${i % 977}`;
    yield `{"id":${i},"ts":${1765000000 + i},"level":"${level}","msg":"${msg}","lat":${100 + (i % 4000)}}\n`;
  }
}

function buildRand4mb() {
  const b = Buffer.allocUnsafe(4194304);
  let s = 0x9e3779b97f4a7c15n;
  for (let i = 0; i < 524288; i++) {
    s = (s ^ (s >> 12n)) & MASK;
    s = (s ^ (s << 25n)) & MASK;
    s = (s ^ (s >> 27n)) & MASK;
    b.writeBigUInt64LE((s * 0x2545f4914f6cdd1dn) & MASK, i * 8);
  }
  return b;
}

const FIXTURES = {
  'csv_18k.csv': { bytes: 881124, build: () => buildText(csvLines) },
  'regex_corpus.txt': { bytes: 4670098, build: () => buildText(regexLines) },
  'ndjson_64k.ndjson': { bytes: 6143230, build: () => buildText(ndjsonLines) },
  'rand_4mb.bin': { bytes: 4194304, build: buildRand4mb },
};

const WORKLOADS = [
  { id: 'csv_parse', fixture: 'csv_18k.csv', desc: 'RFC 4180 span parse' },
  { id: 'csv_count', fixture: 'csv_18k.csv', desc: 'CSV row/field count' },
  { id: 'regex_multi', fixture: 'regex_corpus.txt', desc: '16-literal search' },
  { id: 'json_ndjson', fixture: 'ndjson_64k.ndjson', desc: '64k NDJSON parse' },
  { id: 'blake3_4mb', fixture: 'rand_4mb.bin', desc: 'BLAKE3 4 MiB' },
  { id: 'sha256_4mb', fixture: 'rand_4mb.bin', desc: 'SHA-256 4 MiB' },
];

const sha256 = (b) => createHash('sha256').update(b).digest('hex');

function gzipSize9n(bytes) {
  const res = spawnSync('gzip', ['-9', '-n', '-c'], { input: bytes, maxBuffer: 64 * 1024 * 1024 });
  if (res.status === 0 && res.stdout) return res.stdout.length;
  return gzipSync(bytes, { level: 9 }).length;
}

function foldFrom(payload, seed, iters) {
  let h = 0n;
  const s = BigInt(seed);
  for (let i = 0n; i < BigInt(iters); i++) {
    h = (((h * P) & MASK) ^ ((payload ^ s ^ i) & MASK)) & MASK;
  }
  return h;
}

function fail(msg) {
  console.error(`WASM DUEL GATE FAILED: ${msg}`);
  process.exit(1);
}

function parseArgs(argv) {
  const opts = {
    ny: null,
    c: null,
    fixtures: DEFAULT_FIXTURES,
    expected: DEFAULT_EXPECTED,
    json: null,
    freeze: false,
    probeC: false,
    samples: 21,
    warmups: 5,
    minMs: 25,
    extras: [],
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--ny') opts.ny = resolve(argv[++i]);
    else if (a === '--c') opts.c = resolve(argv[++i]);
    else if (a === '--fixtures') opts.fixtures = resolve(argv[++i]);
    else if (a === '--expected') opts.expected = resolve(argv[++i]);
    else if (a === '--json') opts.json = resolve(argv[++i]);
    else if (a === '--freeze') opts.freeze = true;
    else if (a === '--probe-c') opts.probeC = true;
    else if (a === '--samples') opts.samples = Number(argv[++i]);
    else if (a === '--warmups') opts.warmups = Number(argv[++i]);
    else if (a === '--min-ms') opts.minMs = Number(argv[++i]);
    else if (a === '--extra') {
      const spec = argv[++i];
      const eq = spec.indexOf('=');
      if (eq <= 0) fail(`invalid --extra spec '${spec}' (expected label=path)`);
      opts.extras.push({ label: spec.slice(0, eq), path: resolve(spec.slice(eq + 1)) });
    } else if (a === '--help' || a === '-h') {
      console.log('Usage: run.mjs --ny <ny.wasm> --c <c.wasm> [--fixtures DIR] [--expected FILE] [--extra label=path] [--json OUT] [--freeze] [--samples N] [--warmups N] [--min-ms MS]');
      process.exit(0);
    } else {
      fail(`unknown option '${a}'`);
    }
  }
  return opts;
}

function readSums(path) {
  if (!existsSync(path)) fail(`missing ${path}`);
  const out = {};
  for (const line of readFileSync(path, 'utf8').split('\n')) {
    const t = line.trim();
    if (!t || t.startsWith('#')) continue;
    const m = /^([0-9a-f]{64})\s+(\S+)$/.exec(t);
    if (!m) fail(`${path}: malformed line '${line}'`);
    out[m[2]] = m[1];
  }
  return out;
}

function ensureFixtures(dir) {
  mkdirSync(dir, { recursive: true });
  const sumsPath = join(dir, 'SHA256SUMS');
  const pinned = readSums(sumsPath);
  const out = {};
  for (const [name, spec] of Object.entries(FIXTURES)) {
    const p = join(dir, name);
    let bytes = existsSync(p) ? readFileSync(p) : null;
    if (!bytes) {
      bytes = spec.build();
      writeFileSync(p, bytes);
    }
    if (bytes.length !== spec.bytes) {
      fail(`fixture ${name}: length ${bytes.length} != expected ${spec.bytes}`);
    }
    const h = sha256(bytes);
    if (!pinned[name] || pinned[name] !== h) {
      fail(`fixture ${name}: sha256 ${h} != pinned ${pinned[name]}`);
    }
    out[name] = bytes;
  }
  return out;
}

function readExpected(path) {
  if (!existsSync(path)) fail(`missing ${path} (run with --freeze after verifying ny === c)`);
  const out = {};
  for (const line of readFileSync(path, 'utf8').split('\n')) {
    const t = line.trim();
    if (!t || t.startsWith('#')) continue;
    const parts = t.split('\t');
    if (parts.length < 3) fail(`${path}: malformed line '${line}'`);
    out[parts[0]] = { checksum: BigInt(parts[1]), bytes: Number(parts[2]) };
  }
  return out;
}

function inspectModule(label, path, prefix) {
  if (!existsSync(path)) fail(`${label}: missing binary ${path}`);
  const bytes = readFileSync(path);
  const mod = new WebAssembly.Module(bytes);
  const imports = WebAssembly.Module.imports(mod);
  if (imports.length !== 0) {
    fail(`${label}: expected 0 host imports, got ${imports.length} (${imports.map((x) => `${x.module}.${x.name}`).join(', ')})`);
  }
  const names = WebAssembly.Module.customSections(mod, 'name');
  if (names.length !== 0) {
    fail(`${label}: expected 0 'name' custom sections, got ${names.length}`);
  }
  const expNames = new Set(WebAssembly.Module.exports(mod).map((e) => e.name));
  const required = ['memory', `${prefix}_alloc`, `${prefix}_free`, ...WORKLOADS.map((w) => `${prefix}_bench_${w.id}`)];
  const missing = required.filter((r) => !expNames.has(r));
  if (missing.length > 0) {
    fail(`${label}: missing required exports: ${missing.join(', ')}`);
  }
  const customs = [];
  for (const sec of ['name', 'producers', 'target_features']) {
    if (WebAssembly.Module.customSections(mod, sec).length > 0) customs.push(sec);
  }
  return {
    label,
    path,
    prefix,
    bytes,
    mod,
    raw: bytes.length,
    gzip: gzipSize9n(bytes),
    sha256: sha256(bytes),
    imports: imports.length,
    exports: [...expNames].sort(),
    customSections: customs,
  };
}

function instantiateAndLoad(info, fixtures) {
  const inst = new WebAssembly.Instance(info.mod, {});
  const ex = inst.exports;
  const ptrs = {};
  for (const [name, buf] of Object.entries(fixtures)) {
    const p = ex[`${info.prefix}_alloc`](buf.length, 16) >>> 0;
    if (!p) fail(`${info.label}: alloc failed for ${name} (${buf.length} B)`);
    new Uint8Array(ex.memory.buffer, p, buf.length).set(buf);
    ptrs[name] = { ptr: p, len: buf.length };
  }
  return { info, ex, ptrs };
}

function median(xs) {
  const s = [...xs].sort((a, b) => a - b);
  const m = Math.floor(s.length / 2);
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
}

function p95(xs) {
  const s = [...xs].sort((a, b) => a - b);
  const idx = Math.min(s.length - 1, Math.ceil(s.length * 0.95) - 1);
  return s[idx];
}

function geomean(xs) {
  return Math.exp(xs.reduce((acc, x) => acc + Math.log(x), 0) / xs.length);
}

function calibrateIters(fn, ptr, len, minMs) {
  let iters = 1;
  while (true) {
    const t0 = now();
    fn(ptr, len, 0, iters);
    const dt = now() - t0;
    if (dt >= minMs) return iters;
    if (dt < 0.25) iters *= 8;
    else {
      const next = Math.ceil((iters * minMs) / dt);
      iters = Math.max(iters + 1, next);
    }
    if (iters > 1000000) fail('calibration exceeded 1e6 iterations');
  }
}

function calibrateLivenessBase(fn, ptr, len) {
  let iters = 1;
  while (true) {
    const t0 = now();
    fn(ptr, len, 17, iters);
    const dt = now() - t0;
    if (dt >= 8) return iters;
    if (dt < 0.25) iters *= 4;
    else iters = Math.max(iters + 1, Math.ceil((iters * 8) / dt));
    if (iters > 200000) fail('liveness calibration exceeded 2e5 iterations');
  }
}

function livenessCheck(side, w, payload) {
  const fn = side.ex[`${side.info.prefix}_bench_${w.id}`];
  const { ptr, len } = side.ptrs[w.fixture];
  const base = calibrateLivenessBase(fn, ptr, len);
  const t1s = [];
  const t10s = [];
  for (let r = 0; r < 5; r++) {
    let t0 = now();
    const h1 = u64(fn(ptr, len, 31 + r, base));
    t1s.push(now() - t0);
    if (h1 !== foldFrom(payload, 31 + r, base)) {
      fail(`${side.info.label} ${w.id}: liveness 1x checksum mismatch`);
    }
    t0 = now();
    const h10 = u64(fn(ptr, len, 91 + r, base * 10));
    t10s.push(now() - t0);
    if (h10 !== foldFrom(payload, 91 + r, base * 10)) {
      fail(`${side.info.label} ${w.id}: liveness 10x checksum mismatch`);
    }
  }
  const ratio = median(t10s) / median(t1s);
  if (ratio < 8.5 || ratio > 11.5) {
    fail(`${side.info.label} ${w.id}: liveness ratio ${ratio.toFixed(2)} outside [8.5, 11.5]`);
  }
  return ratio;
}

function main() {
  const opts = parseArgs(process.argv.slice(2));
  const fixtures = ensureFixtures(opts.fixtures);

  if (opts.probeC) {
    if (!opts.c) fail('--probe-c requires --c <path>');
    const cInfo = inspectModule('c', opts.c, 'c');
    const cSide = instantiateAndLoad(cInfo, fixtures);
    console.log(`C probe OK: ${cInfo.raw} B raw, ${cInfo.gzip} B gzip, ${cInfo.imports} imports, ${cInfo.customSections.join(',') || 'no custom sections'}`);
    for (const w of WORKLOADS) {
      const { ptr, len } = cSide.ptrs[w.fixture];
      const h = u64(cSide.ex[`c_bench_${w.id}`](ptr, len, 0, 1));
      console.log(`${w.id}\t${h}\t${len}`);
    }
    return;
  }

  if (!opts.ny || !opts.c) fail('both --ny and --c are required');

  const nyInfo = inspectModule('ny', opts.ny, 'ny');
  const cInfo = inspectModule('c', opts.c, 'c');
  if (nyInfo.sha256 === cInfo.sha256) {
    fail(`ny and c binaries are identical (sha256=${nyInfo.sha256})`);
  }

  const nySide = instantiateAndLoad(nyInfo, fixtures);
  const cSide = instantiateAndLoad(cInfo, fixtures);

  const payloads = {};
  for (const w of WORKLOADS) {
    const nh = u64(nySide.ex[`ny_bench_${w.id}`](nySide.ptrs[w.fixture].ptr, nySide.ptrs[w.fixture].len, 0, 1));
    const ch = u64(cSide.ex[`c_bench_${w.id}`](cSide.ptrs[w.fixture].ptr, cSide.ptrs[w.fixture].len, 0, 1));
    if (nh !== ch) {
      fail(`checksum mismatch on ${w.id}: ny=${nh} != c=${ch}`);
    }
    payloads[w.id] = nh;
  }

  if (opts.freeze) {
    const lines = [
      '# workload\tpayload_checksum\tfixture_bytes (pinned from verified ny===c run)',
      ...WORKLOADS.map((w) => `${w.id}\t${payloads[w.id]}\t${fixtures[w.fixture].length}`),
    ];
    writeFileSync(opts.expected, lines.join('\n') + '\n');
    console.log(`Froze ${opts.expected}`);
  }

  const expected = readExpected(opts.expected);
  for (const w of WORKLOADS) {
    const exp = expected[w.id];
    if (!exp) fail(`${opts.expected}: missing workload ${w.id}`);
    if (exp.bytes !== fixtures[w.fixture].length) {
      fail(`${w.id}: fixture bytes ${fixtures[w.fixture].length} != expected ${exp.bytes}`);
    }
    if (payloads[w.id] !== exp.checksum) {
      fail(`${w.id}: payload checksum ${payloads[w.id]} != pinned ${exp.checksum}`);
    }
  }

  const results = [];
  const ratios = [];
  for (const w of WORKLOADS) {
    const nyFn = nySide.ex[`ny_bench_${w.id}`];
    const cFn = cSide.ex[`c_bench_${w.id}`];
    const np = nySide.ptrs[w.fixture];
    const cp = cSide.ptrs[w.fixture];
    const payload = payloads[w.id];

    const itersNy = calibrateIters(nyFn, np.ptr, np.len, opts.minMs);
    const itersC = calibrateIters(cFn, cp.ptr, cp.len, opts.minMs);
    const iters = Math.max(itersNy, itersC);

    for (let u = 0; u < opts.warmups; u++) {
      const seed = 100 + u;
      const want = foldFrom(payload, seed, iters);
      if (u64(nyFn(np.ptr, np.len, seed, iters)) !== want) fail(`ny ${w.id}: warmup ${u} checksum mismatch`);
      if (u64(cFn(cp.ptr, cp.len, seed, iters)) !== want) fail(`c ${w.id}: warmup ${u} checksum mismatch`);
    }

    const nyMs = [];
    const cMs = [];
    for (let s = 0; s < opts.samples; s++) {
      const seedBase = 1000 + s * 4;
      const order = s % 2 === 0 ? ['ny', 'c', 'c', 'ny'] : ['c', 'ny', 'ny', 'c'];
      const want0 = foldFrom(payload, seedBase, iters);
      for (const who of order) {
        const t0 = now();
        const got = who === 'ny'
          ? u64(nyFn(np.ptr, np.len, seedBase, iters))
          : u64(cFn(cp.ptr, cp.len, seedBase, iters));
        const dt = (now() - t0) / iters;
        if (got !== want0) fail(`${who} ${w.id}: sample ${s} checksum mismatch`);
        if (who === 'ny') nyMs.push(dt);
        else cMs.push(dt);
      }
    }

    const nyLive = livenessCheck(nySide, w, payload);
    const cLive = livenessCheck(cSide, w, payload);
    const nyMed = median(nyMs);
    const cMed = median(cMs);
    const ratio = nyMed / cMed;
    ratios.push(ratio);
    results.push({
      id: w.id,
      desc: w.desc,
      fixture: w.fixture,
      fixture_bytes: fixtures[w.fixture].length,
      iters,
      checksum: payload.toString(),
      ny_med_ms: nyMed,
      ny_p95_ms: p95(nyMs),
      c_med_ms: cMed,
      c_p95_ms: p95(cMs),
      ratio_ny_over_c: ratio,
      ny_liveness: nyLive,
      c_liveness: cLive,
    });
  }

  const extras = [];
  for (const ex of opts.extras) {
    const pfx = ex.label.startsWith('c_') || ex.label === 'c' ? 'c' : 'ny';
    const info = inspectModule(ex.label, ex.path, pfx);
    extras.push({ label: ex.label, raw: info.raw, gzip: info.gzip, sha256: info.sha256, custom_sections: info.customSections });
  }

  const gm = geomean(ratios);
  console.log('');
  console.log('### Wasm Duel Sizes (exact executed bytes)');
  console.log('| Module | Raw (B) | Gzip -9 -n (B) | Imports | `name` sec | Other custom |');
  console.log('|---|---:|---:|---:|---:|---|');
  console.log(`| ny (${opts.ny.split('/').pop()}) | ${nyInfo.raw.toLocaleString()} | ${nyInfo.gzip.toLocaleString()} | ${nyInfo.imports} | 0 | ${nyInfo.customSections.join(', ') || 'none'} |`);
  console.log(`| c (${opts.c.split('/').pop()}) | ${cInfo.raw.toLocaleString()} | ${cInfo.gzip.toLocaleString()} | ${cInfo.imports} | 0 | ${cInfo.customSections.join(', ') || 'none'} |`);
  for (const ex of extras) {
    console.log(`| ${ex.label} (extra) | ${ex.raw.toLocaleString()} | ${ex.gzip.toLocaleString()} | 0 | 0 | ${ex.custom_sections.join(', ') || 'none'} |`);
  }
  console.log('');
  console.log(`### Wasm Duel Timings (${opts.warmups} warmups, ${opts.samples} ABBA pairs, >= ${opts.minMs} ms/sample, node ${process.version})`);
  console.log('| Workload | Fixture (B) | Iters | ny med (ms) | ny p95 | c med (ms) | c p95 | ny/c | live ny | live c |');
  console.log('|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|');
  for (const r of results) {
    console.log(`| \`${r.id}\` | ${r.fixture_bytes.toLocaleString()} | ${r.iters} | ${r.ny_med_ms.toFixed(3)} | ${r.ny_p95_ms.toFixed(3)} | ${r.c_med_ms.toFixed(3)} | ${r.c_p95_ms.toFixed(3)} | ${r.ratio_ny_over_c.toFixed(2)}× | ${r.ny_liveness.toFixed(2)} | ${r.c_liveness.toFixed(2)} |`);
  }
  console.log(`| **geomean (ny/c)** | | | | | | | **${gm.toFixed(2)}×** | | |`);
  console.log('');
  console.log(`All 10 anti-cheat gates PASSED (size ratio ny/c: ${(nyInfo.raw / cInfo.raw).toFixed(2)}× raw, ${(nyInfo.gzip / cInfo.gzip).toFixed(2)}× gzip).`);

  if (opts.json) {
    const out = {
      runtime: `node ${process.version}`,
      fixtures_dir: opts.fixtures,
      expected_path: opts.expected,
      warmups: opts.warmups,
      samples: opts.samples,
      min_ms: opts.minMs,
      ny: { path: nyInfo.path, raw: nyInfo.raw, gzip: nyInfo.gzip, sha256: nyInfo.sha256, imports: nyInfo.imports, exports: nyInfo.exports, custom_sections: nyInfo.customSections },
      c: { path: cInfo.path, raw: cInfo.raw, gzip: cInfo.gzip, sha256: cInfo.sha256, imports: cInfo.imports, exports: cInfo.exports, custom_sections: cInfo.customSections },
      extras,
      geomean_ny_over_c: gm,
      workloads: results,
    };
    mkdirSync(dirname(opts.json), { recursive: true });
    writeFileSync(opts.json, JSON.stringify(out, null, 2) + '\n');
  }
}

main();
