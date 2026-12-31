// Run from the repository root with node path/to/nyr.cjs BUILD_DIR.
// Exercise the same JavaScript ABI that make web embeds in its runner.
const {execFileSync} = require('node:child_process');
const os = require('node:os');
const path = require('node:path');
const fs = require('node:fs');
const assert = require('node:assert/strict');
const build = path.resolve(process.argv[2] || 'build/release');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'nyr-web-'));
process.on('exit', () => fs.rmSync(tmp, {recursive:true, force:true}));
const probe = path.join(tmp, 'abi.wasm');
execFileSync('clang', ['--target=wasm32-unknown-unknown', '-Os', '-nostdlib',
  '-mbulk-memory', '-ffreestanding', '-Wl,--no-entry', '-Wl,--export-all',
  '-Wl,--allow-undefined', '-Wl,--initial-memory=2097152',
  'src/cmd/tools/wasm/web/runtime.c', '-o', probe]);
const src = fs.readFileSync('etc/assets/website/wasm/wasm.js', 'utf8');
const lib = src.slice(src.indexOf('const SCRATCH ='), src.indexOf('  function makeImports('));
const browser = new Function(`
  const NY_TRUE = 8n, NY_FALSE = 2n;
  const enc = new TextEncoder(), dec = new TextDecoder();
  ${lib}
  return {ny, makeRuntimeImports, addRuntimeFallbacks};
`)();
const {ny} = browser;
globalThis.__nyWebDicts = Object.create(null);
globalThis.__nyWebTbufs = Object.create(null);
const memoryRef = {};
const host = browser.makeRuntimeImports({}, memoryRef, {});
browser.addRuntimeFallbacks(host, memoryRef);
const moduleBytes = fs.readFileSync(probe);
const moduleObj = new WebAssembly.Module(moduleBytes);
const fallback = Object.create(null);
const env = Object.create(null);
for (const {name} of WebAssembly.Module.imports(moduleObj)) {
  assert.equal(typeof host[name], 'function', name);
  fallback[name] = 0;
  env[name] = (...args) => { fallback[name]++; return host[name](...args); };
}
const instance = new WebAssembly.Instance(moduleObj, {env});
const wasm = instance.exports;
memoryRef.memory = wasm.memory;
memoryRef.heapStart = memoryRef.heapTop = Number(wasm.__heap_base.value);
new Function('instance', 'ny', 'memoryRef', fs.readFileSync('src/cmd/tools/wasm/web/index.js','utf8'))(instance, ny, memoryRef);
assert.ok(memoryRef._nyIndexBase > 0);
const tail = new Uint8Array(wasm.memory.buffer).length - 6;
const overlap = new Uint8Array(wasm.memory.buffer, tail, 6);
overlap.set([1, 2, 3, 4, 5, 6]);
assert.equal(host.memmove(tail + 1, tail, 5), tail + 1);
assert.deepEqual([...overlap], [1, 1, 2, 3, 4, 5]);
host.memmove(tail, tail + 1, 5);
assert.deepEqual([...overlap], [1, 2, 3, 4, 5, 5]);
assert.throws(() => host.memmove(tail, tail + 1, 6), WebAssembly.RuntimeError);
overlap.fill(0);
let checks = 0;
function check(name, ...args) {
  const expected = host[name](...args);
  const actual = wasm[name](...args);
  assert.equal(actual, expected, name + '(' + args + ')');
  checks++;
}
const float = ny.fltFromNumber(memoryRef, -2.125);
const words = [0n, 1n, -1n, 2n, 4n, 8n, 121n, 4096n, 9007199254740993n, -9223372036854775808n,
               9223372036854775807n, float, float + (1n << 32n)];
for (const word of words) {
  check('rt_value_tag', word);
  check('rt_any_to_f64', word);
  check('rt_len', word);
  for (const tag of [0n, 110n, 221n, 100n, 120n]) check('rt_native_has_tag', word, tag);
  for (const v of words) {
    check('rt_i64_min', word, v);
    check('rt_i64_max', word, v);
  }
}
for (const stride of [8n, 24n, 32n]) {
  const buf = host.rt_tbuf_new_raw(8n, stride);
  for (const [i, v] of [1n, -3n, 0n, 3n, 4097n, float, 8195n, 7n].entries())
    host.rt_tbuf_set_tagged(buf, BigInt(i), v);
  const misses = fallback.rt_tbuf_index_any_f64;
  check('rt_tbuf_index_any_f64', buf, 5n);
  if (stride !== 32n) assert.equal(fallback.rt_tbuf_index_any_f64, misses);
  for (const idx of [-1n,0n,1n,2n,3n,4n,5n,6n,7n,8n,1n << 48n]) {
    check('rt_tbuf_index_any_raw', buf, idx);
    check('rt_tbuf_index_any_f64', buf, idx);
  }
  check('rt_len', buf);
  check('rt_len_strict', buf);
  check('rt_tbuf_index_any_raw', buf + (1n << 32n), 1n);
  // Growth redirects old pointers through the JS registry.
  const next = host.rt_tbuf_append_tagged(buf, 333n);
  assert.notEqual(next, buf);
  host.rt_tbuf_set_tagged(next, 0n, 555n);
  for (const p of [buf, next]) {
    check('rt_len', p);
    check('rt_tbuf_index_any_raw', p, 0n);
    check('rt_tbuf_index_any_f64', p, 8n);
  }
  // Truncated counts, malformed headers, memory growth and cache collisions.
  const p = Number(next);
  const dv = ny.dv(memoryRef);
  for (const offset of [8, 16, 24, 32]) {
    const saved = dv.getBigInt64(p-offset, true);
    dv.setBigInt64(p-offset, -1n, true);
    const calls = fallback.rt_tbuf_index_any_raw;
    check('rt_tbuf_index_any_raw', next, 0n);
    assert.ok(fallback.rt_tbuf_index_any_raw > calls);
    dv.setBigInt64(p-offset, saved, true);
  }
  wasm.memory.grow(4);
  ny.markObject(memoryRef, p + 262144);
  check('rt_len', next);
  check('rt_tbuf_index_any_raw', next, 0n);
}
ny.unmarkObject(memoryRef, Number(float));
check('rt_value_tag', float);
check('rt_native_has_tag', float, 110n);
const ptr = BigInt(ny.alloc(memoryRef, 48));
const bytes = ny.u8(memoryRef);
for (let i=0; i<48; i++) bytes[Number(ptr)+i]=i;
const want = bytes.slice(Number(ptr), Number(ptr)+48);
want.copyWithin(4, 0, 27);
assert.equal(wasm.rt_copy_mem_raw(ptr+4n, ptr, 27n), ptr+4n);
assert.deepEqual(bytes.slice(Number(ptr), Number(ptr)+48), want);
for (const n of [-1n, 9223372036854775807n]) check('rt_copy_mem_raw', ptr, ptr+1n, n);
console.log(checks, 'browser ABI comparisons passed');

// Compile through NYR without the companion C runtime. Every signed
// extremum must be selected by the module itself, including reversed bounds.
const source = path.join(tmp, 'extrema.ny');
const binary = path.join(tmp, 'extrema.wasm');
fs.writeFileSync(source, `use core
fn clip(i64 x, i64 lo, i64 hi) i64 { return clamp(x, lo, hi) }
fn smaller(i64 a, i64 b) i64 { return min(a, b) }
fn larger(i64 a, i64 b) i64 { return max(a, b) }
`);
const options = {...process.env, NYTRIX_ROOT:process.cwd(),
  NYTRIX_CORE_PATH:path.join(build, 'core.ny'), NYTRIX_CACHE_DIR:tmp};
delete options.NYTRIX_WASM_BROWSER_RUNTIME;
execFileSync(path.join(build, 'ny-full'), ['--wasm', '--parallel=off', '-emit-only',
  '--emit-wasm=' + binary, '--wasm-export=clip,smaller,larger', source], {env:options});
const extrema = new WebAssembly.Module(fs.readFileSync(binary));
assert.deepEqual(WebAssembly.Module.imports(extrema), []);
const {clip, smaller, larger} = new WebAssembly.Instance(extrema).exports;
let cases = 0;
for (const a of words) {
  for (const b of words) {
    // The min/max facade returns a tagged dynamic integer. Clamp stays raw.
    assert.equal(smaller(a,b), BigInt.asIntN(63, a < b ? a : b));
    assert.equal(larger(a,b), BigInt.asIntN(63, a > b ? a : b));
    cases += 2;
    for (const c of words) {
      const lower = a > b ? a : b;
      assert.equal(clip(a,b,c), lower < c ? lower : c);
      cases++;
    }
  }
}
console.log(cases, 'signed extrema comparisons passed without host imports');
