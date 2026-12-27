#!/usr/bin/env python3
"""Play a packaged `./make web` app in headless software Chromium.

Usage: play.py DIR [--keys W,S] [--seconds N] [--shot OUT.png] [--json OUT.json]

Checks that the page reports SwiftShader (never a hardware GPU), the game
keeps presenting frames, the canvas is not blank, and held keys change the
picture. Prints cold load, frame-time and memory numbers (software
rendering: compare runs, not absolute speed). Audio is muted.
"""
import argparse
import urllib.parse, json, sys, threading, time
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ARGS = ["--headless=new", "--use-gl=angle", "--use-angle=swiftshader",
        "--enable-unsafe-swiftshader", "--disable-gpu-compositing",
        "--mute-audio", "--no-proxy-server", "--disable-background-networking"]

# Reads the presented framebuffer (preserveDrawingBuffer is on) and reduces
# it to a coarse signature: non-black fraction, distinct colours, and a
# 16x9 grid of luma sums that moves when the game state changes.
SAMPLE = """() => {
  const c = document.getElementById('glCanvas');
  const gl = c.getContext('webgl2');
  const w = gl.drawingBufferWidth, h = gl.drawingBufferHeight;
  const px = new Uint8Array(w * h * 4);
  gl.readPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, px);
  let lit = 0; const colours = new Set(); const grid = new Array(144).fill(0);
  for (let y = 0; y < h; y += 2) for (let x = 0; x < w; x += 2) {
    const i = (y * w + x) * 4, l = px[i] + px[i + 1] + px[i + 2];
    if (l > 24) lit++;
    if (colours.size < 4096) colours.add((px[i] << 16) | (px[i + 1] << 8) | px[i + 2]);
    grid[Math.min(8, (y * 9 / h) | 0) * 16 + Math.min(15, (x * 16 / w) | 0)] += l;
  }
  return {w, h, lit: lit / ((w >> 1) * (h >> 1)), colours: colours.size, grid,
          presented: Number(c.dataset.presented || 0)};
}"""

# Input latency: dispatch a keydown in the page, then count the time until
# a presented frame's signature differs from the frame before the press.
LATENCY = """(code) => new Promise(done => {
  const c = document.getElementById('glCanvas');
  const sig = () => { const gl = c.getContext('webgl2'); const w = gl.drawingBufferWidth, h = gl.drawingBufferHeight;
    const px = new Uint8Array(w * h * 4); gl.readPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, px);
    let s = 0; for (let i = 0; i < px.length; i += 40) s = (s * 31 + px[i]) | 0; return s; };
  requestAnimationFrame(() => {
    const before = sig(), n0 = Number(c.dataset.presented || 0), t0 = performance.now();
    window.dispatchEvent(new KeyboardEvent('keydown', {code, key: code}));
    (function poll() {
      const n = Number(c.dataset.presented || 0);
      if (n !== n0 && sig() !== before) {
        window.dispatchEvent(new KeyboardEvent('keyup', {code, key: code}));
        return done({ms: performance.now() - t0, frames: n - n0});
      }
      if (performance.now() - t0 > 2000) return done({ms: -1, frames: n - n0});
      requestAnimationFrame(poll);
    })();
  });
})"""

# Static renderer fixture. Test actual presentation, including pixels on both
# sides of the depth pass. Draw counters alone cannot catch an opaque overlay.
RENDER_PIXELS = """() => {
  const g = document.getElementById("glCanvas").getContext("webgl2");
  const w = g.drawingBufferWidth, h = g.drawingBufferHeight;
  const px = new Uint8Array(w*h*4);
  g.readPixels(0,0,w,h,g.RGBA,g.UNSIGNED_BYTE,px);
  const at = (x,y) => 4*(Math.floor(x)+w*(h-1-Math.floor(y)));
  const white = (x,y) => px.slice(at(x,y),at(x,y)+3).every(c => c>244);
  const gates = [new Set(),new Set()];
  let blue=0;
  for(let y=0;y<h;y+=2) for(let x=0;x<w;x+=2) {
    const i=at(x,y), r=px[i], b=px[i+2];
    if(Math.abs(x-w/2)<h*0.19) {
      if(b>r+40 && b>80) blue++;
    } else {
      const colors=gates[Number(x>w/2)];
      if(colors.size<2048) colors.add((r<<16)|(px[i+1]<<8)|b);
    }
  }
  const receiver = dx => px[at(w/2+dx*h,h*0.69)];
  return {center:white(w/2,h/2), before:white(5,17), after:white(5,5),
          sunlit:receiver(-0.09), shadow:receiver(0.09),
          blue, gates:gates.map(set=>set.size), error:g.getError()};
}"""

RENDERER = """() => {
  const gl = document.createElement('canvas').getContext('webgl2');
  if (!gl) return 'none';
  const e = gl.getExtension('WEBGL_debug_renderer_info');
  return e ? gl.getParameter(e.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER);
}"""

FRAMES = """(ms) => new Promise(done => {
  const c = document.getElementById('glCanvas'), out = [];
  let last = Number(c.dataset.presented || 0), t0 = performance.now(), prev = t0;
  function tick(t) {
    const n = Number(c.dataset.presented || 0);
    if (n !== last) { out.push(t - prev); prev = t; last = n; }
    if (t - t0 < ms) requestAnimationFrame(tick); else done(out);
  }
  requestAnimationFrame(tick);
})"""


def diff(a, b):
    return sum(abs(x - y) for x, y in zip(a["grid"], b["grid"])) / max(1, sum(a["grid"]))


def pct(values, q):
    if not values:
        return 0.0
    s = sorted(values)
    return s[min(len(s) - 1, int(q * len(s)))]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dir")
    ap.add_argument("--renderer-3d", action="store_true", help="check the static 3D renderer fixture")
    ap.add_argument("--keys", default="KeyW,KeyS")
    ap.add_argument("--seconds", type=float, default=3.0)
    ap.add_argument("--shot", default="")
    ap.add_argument("--json", default="")
    ap.add_argument("--browser", default="/usr/bin/chromium")
    ap.add_argument("--min-lit", type=float, default=0.002)
    ap.add_argument("--text", action="store_true", help="print the runner's output panel")
    ap.add_argument("--mobile", action="store_true", help="390x844 touch viewport, 4x CPU throttle")
    ap.add_argument("--trace", default="", help="regex of env imports to count (debugging)")
    ap.add_argument("--env", default="", help="NAME=VALUE;... passed to the runner as ?env=")
    ap.add_argument("--profile", type=float, default=0.0,
                    help="seconds of CPU profile from page load; prints the top self-time functions")
    a = ap.parse_args()
    from playwright.sync_api import sync_playwright

    class Quiet(SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass
    handler = partial(Quiet, directory=a.dir)
    errors, report, fail = [], {}, []
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server, sync_playwright() as pw:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        browser = pw.chromium.launch(executable_path=a.browser, headless=True, args=ARGS)
        if a.mobile:
            page = browser.new_page(viewport={"width": 390, "height": 844}, device_scale_factor=2,
                                    is_mobile=True, has_touch=True)
            page.context.new_cdp_session(page).send("Emulation.setCPUThrottlingRate", {"rate": 4})
            report["profile"] = "mobile 390x844 dpr2 touch cpu/4"
        else:
            page = browser.new_page(viewport={"width": 1280, "height": 720})
            report["profile"] = "desktop 1280x720"
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.on("console", lambda m: errors.append(m.text) if m.type == "error" else
                (print("console:", m.text) if a.text and m.type in ("log", "warning") else None))
        if a.trace:
            page.add_init_script("""(() => { const re = new RegExp(%s); const real = WebAssembly.instantiate;
  window.__trace = {}; WebAssembly.instantiate = async (m, imp) => {
    for (const [k, f] of Object.entries(imp.env || {})) if (re.test(k) && typeof f === 'function')
      imp.env[k] = (...v) => { const t = __trace[k] ||= {n: 0, first: []}; t.n++;
        const r = f(...v); if (t.first.length < 3) t.first.push(v.map(String).join(',') + ' -> ' + String(r)); return r; };
    return real(m, imp); }; })()""" % json.dumps(a.trace))
        renderer = page.evaluate(RENDERER) if page.goto("about:blank") is None else ""
        report["renderer"] = renderer
        if "SwiftShader" not in renderer:
            print("refusing: WebGL renderer is not SwiftShader:", renderer)
            browser.close()
            return 2
        cdp = None
        if a.profile > 0:
            cdp = page.context.new_cdp_session(page)
            cdp.send("Profiler.enable")
            cdp.send("Profiler.setSamplingInterval", {"interval": 1000})
            cdp.send("Profiler.start")
        t0 = time.perf_counter()
        query = "?env=" + urllib.parse.quote(a.env, safe="=;") if a.env else ""
        page.goto(f"http://127.0.0.1:{server.server_port}/index.html{query}#app")
        if cdp:
            page.wait_for_timeout(int(a.profile * 1000))
            prof = cdp.send("Profiler.stop")["profile"]
            nodes = {n["id"]: n for n in prof["nodes"]}
            parent = {c: n["id"] for n in prof["nodes"] for c in n.get("children", [])}
            self_t, total_t = {}, {}
            deltas = prof.get("timeDeltas", [])
            for sid, dt in zip(prof.get("samples", []), deltas):
                fn = nodes[sid]["callFrame"]["functionName"] or "(anon)"
                self_t[fn] = self_t.get(fn, 0) + dt
                seen, cur = set(), sid
                while cur is not None:
                    name = nodes[cur]["callFrame"]["functionName"] or "(anon)"
                    if name not in seen:
                        seen.add(name)
                        total_t[name] = total_t.get(name, 0) + dt
                    cur = parent.get(cur)
            all_t = sum(deltas) or 1
            print("profile self (ms, %):")
            for fn, t in sorted(self_t.items(), key=lambda kv: -kv[1])[:30]:
                print(f"  {t / 1000:9.1f} {100 * t / all_t:5.1f}%  {fn}")
            print("profile total (ms, %):")
            for fn, t in sorted(total_t.items(), key=lambda kv: -kv[1])[:40]:
                print(f"  {t / 1000:9.1f} {100 * t / all_t:5.1f}%  {fn}")
        try:
            page.wait_for_function("Number(document.getElementById('glCanvas').dataset.presented||0)>0",
                                   timeout=60000, polling=10)
            report["first_frame_ms"] = round((time.perf_counter() - t0) * 1000, 1)
        except Exception:
            fail.append("no frame presented within 60 s")
        if not fail and a.renderer_3d:
            page.wait_for_function("document.getElementById('glCanvas').dataset.webgl3dAlpha==='1'")
            pixels = report["pixels"] = page.evaluate(RENDER_PIXELS)
            if not all(pixels[k] for k in ("center", "before", "after")):
                fail.append("missing cube, 2D background or HUD")
            if pixels["blue"] < 10 or min(pixels["gates"]) < 64 or pixels["error"]:
                fail.append("missing transparency or gate material, or WebGL error")
            if pixels["shadow"] < 15 or pixels["sunlit"]-pixels["shadow"] < 20:
                fail.append("indexed wall or directional shadow missing")
            if errors:
                fail.append("browser error during the renderer fixture")
            if a.shot:
                page.screenshot(path=a.shot)
        elif not fail:
            page.wait_for_timeout(500)
            frames = page.evaluate(FRAMES, int(a.seconds * 1000))
            report["frames"] = len(frames)
            report["frame_ms"] = {"mean": round(sum(frames) / max(1, len(frames)), 2),
                                  "p50": round(pct(frames, 0.5), 2), "p95": round(pct(frames, 0.95), 2),
                                  "max": round(max(frames or [0]), 2)}
            if len(frames) < max(5, int(a.seconds * 5)):
                fail.append(f"only {len(frames)} frames in {a.seconds} s")
            base = page.evaluate(SAMPLE)
            report["size"] = f"{base['w']}x{base['h']}"
            report["lit"] = round(base["lit"], 4)
            report["colours"] = base["colours"]
            if base["lit"] < a.min_lit:
                fail.append(f"canvas is blank (lit {base['lit']:.4f})")
            page.locator("#glCanvas").focus()
            moves = {}
            for key in [k for k in a.keys.split(",") if k]:
                before = page.evaluate(SAMPLE)
                page.keyboard.down(key)
                page.wait_for_timeout(600)
                after = page.evaluate(SAMPLE)
                page.keyboard.up(key)
                moves[key] = round(diff(before, after), 4)
                if after["presented"] <= before["presented"]:
                    fail.append(f"frames stalled while holding {key}")
            report["key_change"] = moves
            keys = [k for k in a.keys.split(",") if k]
            if keys:
                lat = [page.evaluate(LATENCY, keys[i % len(keys)]) for i in range(6)]
                ok_lat = [x["ms"] for x in lat if x["ms"] >= 0]
                report["input_latency_ms"] = {"p50": round(pct(ok_lat, 0.5), 1),
                                              "max": round(max(ok_lat or [0]), 1), "samples": len(ok_lat)}
            if a.mobile:
                before = page.evaluate(SAMPLE)
                box = page.locator("#glCanvas").bounding_box()
                page.touchscreen.tap(box["x"] + box["width"] / 2, box["y"] + box["height"] / 2)
                page.wait_for_timeout(300)
                report["touch_frames"] = page.evaluate(SAMPLE)["presented"] - before["presented"]
            if moves and max(moves.values()) <= 0.0:
                fail.append("held keys did not change the picture")
            mem = page.evaluate("""() => ({
              js: performance.memory ? performance.memory.usedJSHeapSize : 0,
              wasm: window.NYTRIX_WASM_DEBUG?.runtime?.()?.memory?.buffer?.byteLength || 0})""")
            report["memory_mb"] = {k: round(v / 1048576, 1) for k, v in mem.items()}
            if a.shot:
                page.screenshot(path=a.shot)
        status = page.evaluate("document.body.innerText.slice(-400)")
        if a.trace:
            report["trace"] = page.evaluate("window.__trace")
        if a.text:
            print(page.evaluate("document.body.innerText"))
        if "runtime error" in status.lower() or "load failed" in status.lower():
            fail.append("runner reported: " + status.strip().replace("\n", " ")[-200:])
        browser.close()
    sizes = {p.name: p.stat().st_size for p in Path(a.dir).iterdir() if p.is_file()}
    report["bytes"] = {k: sizes[k] for k in ("app.wasm", "wasm.js", "assets.data") if k in sizes}
    report["errors"] = errors[:8]
    report["ok"] = not fail
    report["fail"] = fail
    text = json.dumps(report, indent=1)
    print(text)
    if a.json:
        Path(a.json).write_text(text + "\n")
    return 0 if not fail else 1


if __name__ == "__main__":
    sys.exit(main())
