(() => {
  const demos = Array.isArray(window.NYTRIX_WEB_DEMOS) ? window.NYTRIX_WEB_DEMOS : [];
  const $ = (id) => document.getElementById(id);
  const canvas = $("glCanvas");
  const cliStageOutput = $("cliStageOutput");
  const out = $("outputLog");
  const demoItems = $("demoItems");
  const controls = $("controlGrid");
  const wasmFile = $("wasmFile");
  const runArgsInput = $("runArgs");
  const runEntryInput = $("runEntry");
  const autoRunInput = $("autoRun");
  const mirrorOutputInput = $("mirrorOutput");
  const stage = document.createElement("canvas");
  const ctx = stage.getContext("2d", { alpha: true, willReadFrequently: true });
  const dec = new TextDecoder();
  const enc = new TextEncoder();
  const ENTRY_ORDER = ["ny_web_frame", "ny_web_render", "ny_web_main", "main", "_ny_top_entry"];
  const NATIVE_ENTRY = "_ny_top_entry";
  const NY_TRUE = 8n;
  const NY_FALSE = 2n;

  const _urlParams = new URLSearchParams(location.search);
  const _perfEnabled = _urlParams.get("bench") === "1" || !!window.__nyPerfEnable;
  const _profileImports = _perfEnabled && (_urlParams.get("profileImports") === "1" || !!window.__nyPerfProfileImports);
  const _perf = _perfEnabled ? (window.__nyPerf = {
    enabled: true,
    t0: performance.now(),
    startup: { preloadMs: 0, wasmCompileMs: 0, wasmInstantiateMs: 0, firstPresentMs: 0, shaderCompileCount: 0, shaderCompileMs: 0, wasmBytes: 0, assetsCount: 0, wasmGrowCount: 0 },
    frames: [],
    maxFrames: 2000,
    imports: Object.create(null),
    cur: null,
    reset() { this.frames.length = 0; this.imports = Object.create(null); },
    newFrame() {
      const f = {
        frameId: 0, rafMs: 0, cpuMs: 0, drawPassMs: 0, shadowPassMs: 0, presentMs: 0,
        draws: 0, instancedDraws: 0, triangles: 0, programSwitches: 0, vaoBinds: 0,
        textureBinds: 0, bufferUploads: 0, bufferUploadBytes: 0, texUploads: 0, texUploadBytes: 0,
        uniformCalls: 0, staticShadowHit: 0, dynShadowCasters: 0,
        wasmHeapBytes: 0, wasmGrowCount: this.startup.wasmGrowCount, jsHeapBytes: 0,
        canvasW: canvas.width, canvasH: canvas.height, commands: 0,
      };
      this.cur = f;
      return f;
    },
    commitFrame(f) {
      if (!f) return;
      if (currentRuntime && currentRuntime.memory) f.wasmHeapBytes = currentRuntime.memory.buffer.byteLength;
      if (performance && performance.memory) f.jsHeapBytes = performance.memory.usedJSHeapSize;
      f.wasmGrowCount = this.startup.wasmGrowCount;
      if (this.frames.length >= this.maxFrames) this.frames.shift();
      this.frames.push(f);
      this.cur = null;
    },
  }) : null;
  const standalone = demos.length === 1 && demos[0].id === "app" &&
    !_urlParams.has("debug");
  if (standalone) {
    document.title = demos[0].title;
    document.body.classList.add("standalone");
    canvas.tabIndex = 0;
    canvas.setAttribute("aria-label", document.title);
  }
  const renderOptions = demos.length === 1 ? demos[0].render || {} : {};
  let screenQuad, uploadWidth = 0, uploadHeight = 0;
  let gl = null;
  let program = null;
  let tex = null;
  let webgl3d = null;
  let currentMeta = null;
  let currentRuntime = null;
  let selectedArea = "All";
  let running = true;
  let lastTime = 0;
  let fpsTick = 0;
  let fpsFrames = 0;
  let presentCount = 0;
  let frameTouched = false;
  let framePresented = false;
  const _datasetCache = Object.create(null);
  function setDataset(key, value) {
    if (_datasetCache[key] !== value) {
      _datasetCache[key] = value;
      canvas.dataset[key] = value;
    }
  }
  let runtimeToken = 0;
  let outputLines = [];
  let stdoutLine = "";
  let runArgv = ["ny"];
  let webFrameDt = 1 / 60;
  let assetFonts = new Map();
  let assetCache = new Map();
  let loadedAssetCount = 0;
  let nextFontId = 1;
  let g2dTextures = new Map();
  let nextTextureId = 1;
  let audioContext = null;
  let audioUnavailable = false;
  const fallbackMemory = new WebAssembly.Memory({ initial: 256, maximum: 1024 });
  const input = {
    key: "-", codes: new Set(), pressed: new Set(),
    mouse: [0, 0], buttons: new Set(), pressedButtons: new Set(), scroll: [0, 0],
    /* touches: Map<touchId, [x, y]> in logical stage coordinates */
    touches: new Map(),
    /* startedThisFrame: Set<touchId> for one-shot edge queries */
    touchStarts: new Set(),
    /* IDs removed by touchcancel, consumed by the input facade once. */
    touchCancels: new Set(),
  };
  /* Standard Gamepad mapping (https://w3c.github.io/gamepad/): buttons 0..15
     follow the standard layout (0 = bottom "A", 1 = right "B", ...) and
     axes 0..3 are left/right stick X/Y. `readGamepads` honours an injected
     fake set for headless self-tests (no real device exists under --dump-dom). */
  function readGamepads() {
    const override = window.__nyFakeGamepads;
    const src = (override && override()) || (typeof navigator !== "undefined" && typeof navigator.getGamepads === "function" ? navigator.getGamepads() : null);
    const out = [];
    if (Array.isArray(src)) {
      for (const p of src) if (p && p.connected) out.push(p);
    }
    return out;
  }

  function refreshGamepadStatus() {
    canvas.dataset.gamepadCount = String(readGamepads().length);
  }

  /* Synchronous PCM WAV decoder: parse RIFF/WAVE fmt+data and hand the samples
     to Web Audio as an AudioBuffer. Only the async decodeAudioData handles
     compressed formats (MP3/OGG); WAV PCM is decoded here so the browser asset
     gate can assert decode + playback deterministically. */
  function decodeWavPcm(context, bytes) {
    if (!bytes || bytes.byteLength < 44) return null;
    const u8 = new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const tag = (i, s) => u8[i] === s.charCodeAt(0) && u8[i + 1] === s.charCodeAt(1) && u8[i + 2] === s.charCodeAt(2) && u8[i + 3] === s.charCodeAt(3);
    if (!tag(0, "RIFF") || !tag(8, "WAVE")) return null;
    const findChunk = (id) => {
      let off = 12;
      const view = new DataView(u8.buffer, u8.byteOffset, u8.byteLength);
      while (off + 8 <= u8.byteLength) {
        const size = view.getUint32(off + 4, true);
        if (tag(off, id)) return { off, size };
        off += 8 + size + (size & 1);
      }
      return null;
    };
    const fmt = findChunk("fmt ");
    const data = findChunk("data");
    if (!fmt || !data || data.size === 0) return null;
    const view = new DataView(u8.buffer, u8.byteOffset, u8.byteLength);
    const audioFormat = view.getUint16(fmt.off + 8, true);
    const channels = view.getUint16(fmt.off + 10, true);
    const sampleRate = view.getUint32(fmt.off + 12, true);
    const bitsPerSample = view.getUint16(fmt.off + 22, true);
    if (channels < 1 || sampleRate < 1 || bitsPerSample < 8) return null;
    const pcm = audioFormat === 1;
    const bytesPerSample = bitsPerSample / 8;
    const frames = Math.floor(data.size / (bytesPerSample * channels));
    const buffer = context.createBuffer(channels, frames, sampleRate);
    const dataOff = data.off + 8;
    for (let c = 0; c < channels; c++) {
      const ch = buffer.getChannelData(c);
      for (let f = 0; f < frames; f++) {
        const idx = dataOff + (f * channels + c) * bytesPerSample;
        let sample = 0;
        if (pcm) {
          if (bitsPerSample === 8) sample = (u8[idx] - 128) / 128;
          else if (bitsPerSample === 16) sample = view.getInt16(idx, true) / 32768;
          else if (bitsPerSample === 24) {
            const b0 = u8[idx], b1 = u8[idx + 1], b2 = u8[idx + 2];
            let v = (b0 << 8) | (b1 << 16) | (b2 << 24);
            if (v & 0x800000) v |= 0xff000000;
            sample = v / 8388608;
          } else if (bitsPerSample === 32) sample = view.getInt32(idx, true) / 2147483648;
        } else {
          sample = view.getFloat32(idx, true);
        }
        ch[f] = Math.max(-1, Math.min(1, sample));
      }
    }
    return buffer;
  }

  function wantsCliStage(meta = currentMeta, runtime = currentRuntime) {
    if (runtime && runtime.oneShot) return true;
    const mode = String((meta && meta.mode) || "").toLowerCase();
    return mode === "bench" || mode === "cli" || mode === "native" || mode === "os" || mode === "test";
  }

  function setStageMode(kind) {
    document.body.classList.toggle("cli-mode", kind === "cli");
    document.body.classList.toggle("web-mode", kind === "web");
    if (mirrorOutputInput) mirrorOutputInput.disabled = kind === "cli";
  }

  function refreshCliStage() {
    if (!cliStageOutput) return;
    if (!document.body.classList.contains("cli-mode")) return;
    cliStageOutput.textContent = outputLines.join("\n");
    cliStageOutput.scrollTop = cliStageOutput.scrollHeight;
  }

  function esc(value) {
    return String(value ?? "").replace(/[&<>"']/g, (m) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[m]);
  }

  function mirrorInspectorLog() {
    if (!out) return;
    out.textContent = outputLines.join("\n");
    if (!document.body.classList.contains("cli-mode")) out.scrollTop = out.scrollHeight;
  }

  function log(lines) {
    outputLines = Array.isArray(lines) ? lines.map((x) => String(x)) : [String(lines ?? "")];
    mirrorInspectorLog();
    refreshCliStage();
  }

  function appendLog(...lines) {
    for (const line of lines) outputLines.push(String(line ?? ""));
    mirrorInspectorLog();
    refreshCliStage();
  }

  function resetOutput(lines) {
    stdoutLine = "";
    log(lines);
  }

  function appendStdout(text) {
    stdoutLine += String(text ?? "");
  }

  function flushStdout() {
    // A standalone game hides the runner panel; keep its stdout visible.
    if (standalone) console.log(stdoutLine);
    appendLog(stdoutLine);
    stdoutLine = "";
  }

  function setStatus(id, text, cls = "") {
    const el = $(id);
    if (el) {
      el.textContent = text;
      el.className = "status-pill" + (cls ? " " + cls : "");
    }
  }

  function setKernelStatus(text = "", cls = "") {
    const ready = currentRuntime && currentMeta && currentRuntime.id === currentMeta.id;
    setStatus("wasmStatus", text || (ready ? (currentRuntime.oneShot ? "Native" : "Web Frame") : "None"), cls || (ready ? "ready" : "warn"));
  }

  function audioState() {
    if (audioUnavailable || typeof window.AudioContext !== "function") return "unavailable";
    if (!audioContext) return "ready";
    return audioContext.state || "suspended";
  }

  function refreshAudioStatus() {
    const state = audioState();
    const text = state === "running" ? "Audio" : state === "suspended" ? "Audio suspended" :
      state === "ready" ? "Audio ready" : "Audio unavailable";
    setStatus("audioStatus", text, state === "running" ? "ready" : state === "unavailable" ? "warn" : "");
    canvas.dataset.audioState = state;
  }

  function ensureAudio() {
    if (audioUnavailable || typeof window.AudioContext !== "function") {
      audioUnavailable = true;
      refreshAudioStatus();
      return null;
    }
    if (!audioContext) {
      try {
        audioContext = new window.AudioContext();
        audioContext.addEventListener("statechange", refreshAudioStatus);
      } catch (_) {
        audioUnavailable = true;
      }
    }
    refreshAudioStatus();
    return audioContext;
  }

  function resumeAudio() {
    const context = ensureAudio();
    if (!context || context.state === "running") return;
    context.resume().catch(() => {}).finally(refreshAudioStatus);
  }

  function shutdownAudio() {
    const context = audioContext;
    audioContext = null;
    if (context && context.state !== "closed") context.close().catch(() => {}).finally(refreshAudioStatus);
    else refreshAudioStatus();
  }

  function resetBrowserBoundary() {
    clearInput();
    shutdownAudio();
    if (document.pointerLockElement && document.exitPointerLock) {
      try { document.exitPointerLock(); } catch (_) {}
    }
    input.touches.clear();
    input.touchStarts.clear();
    input.touchCancels.clear();
  }

  function fullscreenActive() {
    return document.fullscreenElement === canvas;
  }

  function pointerLockActive() {
    return document.pointerLockElement === canvas;
  }

  function refreshBrowserRequestState() {
    canvas.dataset.fullscreen = fullscreenActive() ? "1" : "0";
    canvas.dataset.pointerLock = pointerLockActive() ? "1" : "0";
  }

  function requestFullscreen(enabled) {
    if (enabled) {
      if (!fullscreenActive() && typeof canvas.requestFullscreen === "function") {
        canvas.requestFullscreen().catch(() => {}).finally(refreshBrowserRequestState);
      }
    } else if (document.fullscreenElement && typeof document.exitFullscreen === "function") {
      document.exitFullscreen().catch(() => {}).finally(refreshBrowserRequestState);
    }
    refreshBrowserRequestState();
    return fullscreenActive();
  }

  function requestPointerLock(enabled) {
    if (enabled) {
      if (!pointerLockActive() && typeof canvas.requestPointerLock === "function") {
        try {
          const pending = canvas.requestPointerLock();
          if (pending && typeof pending.catch === "function") pending.catch(() => {}).finally(refreshBrowserRequestState);
        } catch (_) {}
      }
    } else if (pointerLockActive() && typeof document.exitPointerLock === "function") {
      document.exitPointerLock();
    }
    refreshBrowserRequestState();
    return pointerLockActive();
  }

  function runtimeModeText(runtime) {
    if (!runtime) return "initializing...";
    if (runtime.oneShot) return "native wasm";
    return "browser runnable";
  }

  function runtimeHeader(meta, runtime) {
    const entry = runtime && runtime.entry ? runtime.entry : "none";
    return [
      meta.source || meta.title || meta.id,
      meta.wasm ? `wasm=${meta.wasm}` : "wasm=local file",
      `entry=${entry}`,
      `argv=${refreshRunArgv(meta).join(" ")}`,
      runtimeModeText(runtime),
    ];
  }

  function syncCanvasSizeToWasm() {
    const mr = currentRuntime && currentRuntime.memoryRef;
    if (mr && mr._canvasSizePtr) {
      ny.u8(mr);
      const ci = mr._canvasSizePtr >>> 2;
      mr._u32[ci] = stage.width >>> 0;
      mr._u32[ci + 1] = stage.height >>> 0;
    }
  }

  function setStageSize(w = canvas.width || 1280, h = canvas.height || 720) {
    if (stage.width !== w) stage.width = w;
    if (stage.height !== h) stage.height = h;
    syncCanvasSizeToWasm();
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.imageSmoothingEnabled = false;
    ctx.fillStyle = "#050708";
    ctx.fillRect(0, 0, w, h);
  }

  function drawStatusSurface(title, lines = []) {
    frameTouched = true;
    setStageSize();
    ctx.fillStyle = "#050608";
    ctx.fillRect(0, 0, stage.width, stage.height);
    ctx.fillStyle = "#0b0d10";
    ctx.fillRect(96, 76, 1088, 568);
    ctx.strokeStyle = "#1d1f24";
    ctx.strokeRect(96.5, 76.5, 1087, 567);
    ctx.fillStyle = "#edf2ef";
    ctx.font = "30px 'Nytrix Monocraft', ui-monospace, monospace";
    ctx.fillText(title, 132, 128);
    // branding
    ctx.font = "12px 'Nytrix Monocraft', ui-monospace, monospace";
    ctx.textAlign = "right";
    ctx.fillStyle = "rgba(147, 160, 155, 0.35)";
    ctx.fillText("NYTRIX", 1184, 114);
    ctx.textAlign = "left";
    // lines
    ctx.font = "15px 'Nytrix Monocraft', ui-monospace, monospace";
    ctx.fillStyle = "#8a9691";
    lines.forEach((line, i) => ctx.fillText(String(line), 132, 180 + i * 26));
    present();
  }

  function wrapCanvasLine(text, maxChars) {
    const words = String(text ?? "").split(/(\s+)/);
    const lines = [];
    let line = "";
    for (const word of words) {
      if (!word) continue;
      if ((line + word).length > maxChars && line.trim().length) {
        lines.push(line.trimEnd());
        line = word.trimStart();
      } else {
        line += word;
      }
    }
    if (line.length) lines.push(line.trimEnd());
    return lines.length ? lines : [""];
  }

  function drawOutputSurface(title = "Output") {
    if (wantsCliStage()) {
      setStageMode("cli");
      refreshCliStage();
      return;
    }
    if (mirrorOutputInput && !mirrorOutputInput.checked) return;
    frameTouched = true;
    setStageSize();
    ctx.fillStyle = "#08090a";
    ctx.fillRect(96, 76, 1088, 568);
    ctx.strokeStyle = "#1d1f24";
    ctx.strokeRect(96.5, 76.5, 1087, 567);
    ctx.fillStyle = "#edf2ef";
    ctx.font = "25px 'Nytrix Monocraft', ui-monospace, monospace";
    ctx.fillText(title, 132, 126);
    // branding
    ctx.font = "12px 'Nytrix Monocraft', ui-monospace, monospace";
    ctx.textAlign = "right";
    ctx.fillStyle = "rgba(147, 160, 155, 0.35)";
    ctx.fillText("NYTRIX", 1184, 114);
    ctx.textAlign = "left";
    ctx.font = "13px 'Nytrix Monocraft', ui-monospace, monospace";
    ctx.fillStyle = "#93a09b";
    const visible = [];
    for (const line of outputLines) {
      for (const wrapped of wrapCanvasLine(line, 112)) visible.push(wrapped);
    }
    const start = Math.max(0, visible.length - 26);
    visible.slice(start).forEach((line, i) => ctx.fillText(line, 132, 160 + i * 18));
    present();
  }

  function drawEmptySurface() {
    drawStatusSurface("Load a Ny module", [
      "Expected exports: ny_web_frame, ny_web_render, ny_web_main, or main.",
      "Optional calls: ny_web_clear, ny_web_rect, ny_web_line, ny_web_text, ny_web_present."
    ]);
  }

  async function preloadAssets(meta) {
    assetFonts = new Map();
    loadedAssetCount = 0;
    globalThis.__nyWebMetaEnv = meta.env && typeof meta.env === "object" ? meta.env : {};
    globalThis.__nyWebEnv = null;
    const assets = Array.isArray(meta.assets) ? meta.assets : [];
    const sha256 = async (bytes) => {
      if (!window.crypto || !window.crypto.subtle) return "";
      const digest = await window.crypto.subtle.digest("SHA-256", bytes);
      return Array.from(new Uint8Array(digest), b => b.toString(16).padStart(2, "0")).join("");
    };
    const pack = meta.assetPack && typeof meta.assetPack === "object" ? meta.assetPack : null;
    let packedBytes = null;
    if (pack && typeof pack.url === "string") {
      const response = await fetch(pack.url);
      if (!response.ok) throw new Error(`${meta.id}: asset pack fetch failed (${response.status})`);
      packedBytes = new Uint8Array(await response.arrayBuffer());
      if (Number.isFinite(pack.bytes) && packedBytes.byteLength !== Number(pack.bytes)) {
        throw new Error(`${meta.id}: asset pack size mismatch`);
      }
    }
    const prepared = [];
    for (const item of assets) {
      const path = typeof item === "string" ? item : String(item && item.path || "");
      if (!path) continue;
      prepared.push({ item, path, base: path.split("/").pop() });
    }
    const loadOne = async ({ item, path, base }) => {
      let bytes;
      if (packedBytes && item && typeof item === "object" && Number.isInteger(item.offset) && Number.isInteger(item.size)) {
        const offset = Number(item.offset);
        const size = Number(item.size);
        if (offset < 0 || size < 0 || offset + size > packedBytes.byteLength) {
          throw new Error(`${meta.id}: invalid packed asset range for ${path}`);
        }
        bytes = packedBytes.slice(offset, offset + size);
      } else {
        const url = typeof item === "string" ? item : String(item && item.url || path);
        const response = await fetch(url);
        if (!response.ok) throw new Error(`${meta.id}: asset fetch failed (${response.status}) ${path}`);
        bytes = new Uint8Array(await response.arrayBuffer());
      }
      if (item && typeof item === "object" && typeof item.sha256 === "string") {
        const digest = await sha256(bytes);
        if (digest && digest !== item.sha256) throw new Error(`${meta.id}: asset hash mismatch for ${path}`);
      }
      loadedAssetCount++;
      assetCache.set(path, bytes);
      if (base && base !== path) assetCache.set(base, bytes);
      if (item && item.preload !== false && /\.(ttf|otf|woff2?)$/i.test(path) && typeof FontFace !== "undefined") {
        const family = `ny-${nextFontId++}`;
        try {
          const face = new FontFace(family, bytes);
          await face.load();
          document.fonts.add(face);
          assetFonts.set(path, { family, size: 0 });
          if (base && base !== path) assetFonts.set(base, { family, size: 0 });
        } catch (err) { console.warn(`${path}: ${err.message}`); }
      }
    };
    const concurrency = 8;
    let cursor = 0;
    const workers = [];
    for (let w = 0; w < Math.min(concurrency, prepared.length); w++) {
      workers.push((async () => {
        while (cursor < prepared.length) {
          const job = prepared[cursor++];
          await loadOne(job);
        }
      })());
    }
    await Promise.all(workers);
    setDataset("assetsLoaded", String(loadedAssetCount));
  }

  function splitArgs(text) {
    const src = String(text || "");
    const out = [];
    let cur = "";
    let quote = "";
    let escNext = false;
    for (let i = 0; i < src.length; i++) {
      const ch = src[i];
      if (escNext) { cur += ch; escNext = false; continue; }
      if (ch === "\\") { escNext = true; continue; }
      if (quote) { if (ch === quote) quote = ""; else cur += ch; continue; }
      if (ch === "'" || ch === "\"") { quote = ch; continue; }
      if (/\s/.test(ch)) { if (cur.length) { out.push(cur); cur = ""; } continue; }
      cur += ch;
    }
    if (escNext) cur += "\\";
    if (cur.length) out.push(cur);
    return out;
  }

  function refreshRunArgv(meta = currentMeta) {
    const userArgs = splitArgs(runArgsInput ? runArgsInput.value : "");
    const id = meta && meta.id ? String(meta.id) : "module";
    runArgv = ["ny", "--wasm", id, ...userArgs];
    return runArgv;
  }

  function selectedEntry(exports) {
    const requested = runEntryInput ? runEntryInput.value.trim() : "";
    if (requested && typeof exports[requested] === "function") return requested;
    if (requested && exports) appendLog(`entry not found: ${requested}`);
    return ENTRY_ORDER.find((name) => typeof exports[name] === "function") || "";
  }

  let _lastFitKey = "";
  function fitCanvas() {
    if (!standalone && currentRuntime?.ran && stage.width > 1 && stage.height > 1) return;
    const host = canvas.parentElement;
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    const budget = webgl3d?.isSoftware && renderOptions.softwarePixels;
    let rw = 0, rh = 0;
    if (host) {
      rw = host.clientWidth;
      rh = host.clientHeight;
    } else {
      const rect = canvas.getBoundingClientRect();
      rw = rect.width;
      rh = rect.height;
    }
    const key = `${rw}x${rh}@${dpr}/${budget}`;
    if (key === _lastFitKey && canvas.width > 1 && canvas.height > 1) return;
    _lastFitKey = key;
    if (host) {
      const cs = getComputedStyle(host);
      const px = (parseFloat(cs.paddingLeft) || 0) + (parseFloat(cs.paddingRight) || 0);
      const py = (parseFloat(cs.paddingTop) || 0) + (parseFloat(cs.paddingBottom) || 0);
      rw = Math.max(1, rw - px);
      rh = Math.max(1, rh - py);
    } else {
      rw = Math.max(1, rw);
      rh = Math.max(1, rh);
    }
    const scale = budget ? Math.min(dpr, Math.sqrt(budget / (rw * rh))) : dpr;
    const w = Math.max(1, Math.floor(rw * scale));
    const h = Math.max(1, Math.floor(rh * scale));
    if (canvas.width !== w || canvas.height !== h) {
      canvas.width = w;
      canvas.height = h;
      if (gl) gl.viewport(0, 0, w, h);
    }
    if (stage.width !== w) stage.width = w;
    if (stage.height !== h) stage.height = h;
    syncCanvasSizeToWasm();
    const sz = `${w}x${h}`;
    if (canvas.dataset.canvasSize !== sz) canvas.dataset.canvasSize = sz;
    if (canvas.dataset.framebuffer !== sz) canvas.dataset.framebuffer = sz;
  }

  function clearInput() {
    input.codes.clear();
    input.pressed.clear();
    input.buttons.clear();
    input.pressedButtons.clear();
    input.touches.clear();
    input.touchStarts.clear();
    input.touchCancels.clear();
  }

  function shader(type, source) {
    const _st = _perf ? performance.now() : 0;
    const s = gl.createShader(type);
    gl.shaderSource(s, source);
    gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
    if (_perf) { _perf.startup.shaderCompileCount++; _perf.startup.shaderCompileMs += performance.now() - _st; }
    return s;
  }

  function initGL() {
    gl = canvas.getContext("webgl2", { alpha: false, antialias: false, preserveDrawingBuffer: true });
    if (!gl) { setStatus("webglStatus", "WebGL2 missing", "warn"); return false; }
    const vs = shader(gl.VERTEX_SHADER, "attribute vec2 p;varying vec2 v;void main(){v=(p+1.0)*0.5;gl_Position=vec4(p,0.0,1.0);}");
    const fs = shader(gl.FRAGMENT_SHADER, "precision mediump float;varying vec2 v;uniform sampler2D tex;void main(){gl_FragColor=texture2D(tex,vec2(v.x,1.0-v.y));}");
    program = gl.createProgram();
    gl.attachShader(program, vs);
    gl.attachShader(program, fs);
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program));
    gl.useProgram(program);
    gl.disable(gl.DEPTH_TEST);
    gl.disable(gl.CULL_FACE);
    gl.disable(gl.BLEND);
    screenQuad = gl.createVertexArray();
    gl.bindVertexArray(screenQuad);
    uploadWidth = uploadHeight = 0;
    const buf = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, buf);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, -1, 1, 1, -1, 1, 1]), gl.STATIC_DRAW);
    const loc = gl.getAttribLocation(program, "p");
    gl.enableVertexAttribArray(loc);
    gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
    gl.bindVertexArray(null);
    tex = gl.createTexture();
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, tex);
    /* The stage contains UI, pixel art, and bitmap fonts. Filtering this
       final blit changes authored pixels, so scale it exactly. */
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    const texLoc = gl.getUniformLocation(program, "tex");
    if (texLoc) gl.uniform1i(texLoc, 0);
    webgl3d = makeWebgl3dRenderer();
    setStatus("webglStatus", "WebGL2", "ready");
    canvas.dataset.presentFilter = "nearest";
    fitCanvas();
    return true;
  }

  function makeWebgl3dRenderer() {
    if (!gl) return null;
    const vs = shader(gl.VERTEX_SHADER, `#version 300 es
      layout(location=0) in vec3 p;
      layout(location=1) in vec4 tint;
      layout(location=2) in vec2 uv;
      layout(location=3) in vec3 normal;
      out vec3 surfaceNormal;
      uniform vec3 origin;
      uniform float scale;
      uniform mat4 viewProjection, model;
      out vec4 paint;
      out vec2 coords;
      out vec3 world;
      void main() {
        paint = tint;
        mat3 m3 = mat3(model);
        vec3 c0 = cross(m3[1], m3[2]);
        vec3 c1 = cross(m3[2], m3[0]);
        vec3 c2 = cross(m3[0], m3[1]);
        float det = dot(m3[0], c0);
        surfaceNormal = (abs(det) > 1e-12 ? mat3(c0, c1, c2) * sign(det) : mat3(1.0)) * normal;
        coords = uv;
        world = (model*vec4(p*scale + origin,1.0)).xyz;
        vec4 clip = viewProjection*vec4(world,1.0);
        // Ny's projection uses a zero-to-one depth range.
        gl_Position = vec4(clip.xy,2.0*clip.z-clip.w,clip.w);
      }`);
    const instVS = shader(gl.VERTEX_SHADER, `#version 300 es
      layout(location=0) in vec3 p;
      layout(location=1) in vec4 tint;
      layout(location=2) in vec2 uv;
      layout(location=3) in vec3 normal;
      layout(location=4) in mat4 iModel;
      layout(location=8) in vec4 iColor;
      out vec3 surfaceNormal;
      uniform vec3 origin;
      uniform float scale;
      uniform mat4 viewProjection;
      out vec4 paint;
      out vec2 coords;
      out vec3 world;
      void main() {
        paint = iColor * tint;
        mat3 m3 = mat3(iModel);
        vec3 c0 = cross(m3[1], m3[2]);
        vec3 c1 = cross(m3[2], m3[0]);
        vec3 c2 = cross(m3[0], m3[1]);
        float det = dot(m3[0], c0);
        surfaceNormal = (abs(det) > 1e-12 ? mat3(c0, c1, c2) * sign(det) : mat3(1.0)) * normal;
        coords = uv;
        world = (iModel*vec4(p*scale + origin,1.0)).xyz;
        vec4 clip = viewProjection*vec4(world,1.0);
        gl_Position = vec4(clip.xy,2.0*clip.z-clip.w,clip.w);
      }`);
    const unlitVS = shader(gl.VERTEX_SHADER, `#version 300 es
      layout(location=0) in vec3 p;
      layout(location=1) in vec4 tint;
      uniform vec3 origin;
      uniform float scale;
      uniform mat4 viewProjection, model;
      uniform vec4 baseColor;
      out vec4 paint;
      void main() {
        paint = baseColor * tint;
        vec3 world = (model*vec4(p*scale + origin,1.0)).xyz;
        vec4 clip = viewProjection*vec4(world,1.0);
        gl_Position = vec4(clip.xy,2.0*clip.z-clip.w,clip.w);
      }`);
    const unlitInstVS = shader(gl.VERTEX_SHADER, `#version 300 es
      layout(location=0) in vec3 p;
      layout(location=1) in vec4 tint;
      layout(location=4) in mat4 iModel;
      layout(location=8) in vec4 iColor;
      uniform vec3 origin;
      uniform float scale;
      uniform mat4 viewProjection;
      out vec4 paint;
      void main() {
        paint = iColor * tint;
        vec3 world = (iModel*vec4(p*scale + origin,1.0)).xyz;
        vec4 clip = viewProjection*vec4(world,1.0);
        gl_Position = vec4(clip.xy,2.0*clip.z-clip.w,clip.w);
      }`);
    const unlitFS = shader(gl.FRAGMENT_SHADER, `#version 300 es
      precision mediump float;
      in vec4 paint;
      out vec4 outColor;
      void main() { outColor = paint; }`);
    const depthVS = shader(gl.VERTEX_SHADER, `#version 300 es
      precision highp float;
      layout(location=0) in vec3 p;
      uniform vec3 origin;
      uniform float scale;
      uniform mat4 mvp;
      void main() {
        gl_Position = mvp * vec4(p * scale + origin, 1.0);
      }`);
    const depthInstVS = shader(gl.VERTEX_SHADER, `#version 300 es
      precision highp float;
      layout(location=0) in vec3 p;
      layout(location=4) in mat4 iMvp;
      uniform vec3 origin;
      uniform float scale;
      void main() {
        gl_Position = iMvp * vec4(p * scale + origin, 1.0);
      }`);
    const fs = shader(gl.FRAGMENT_SHADER, `#version 300 es
      precision highp float;
      in vec4 paint;
      in vec2 coords;
      in vec3 world;
      uniform vec3 eye;
      uniform bool effect;
      out vec4 outColor;
      in vec3 surfaceNormal;
      uniform vec4 baseColor, sun, liquid;
      uniform mat4 sunProjection;
      uniform vec2 sunFilter;
      uniform highp sampler2D sunMap;
      uniform bool lit;
      uniform bool fastShadow;
      uniform bool useInstColor;
      float sunDepth(int id, int row, vec2 size, vec2 px) {
        return texelFetch(sunMap,ivec2(px),0).r;
      }
      /* NY_SCENE_SHADERS */
      #ifdef NY_SCENE
      float gateNoise(vec2 p) {
        vec2 i = floor(p), t = fract(p);
        t = t*t*(3.0-2.0*t);
        vec4 h = fract(vec4(0.0,0.1031,0.11369,0.21679)+dot(i,vec2(0.1031,0.11369)));
        h *= h+19.19;
        h = fract(h*(h+7.13));
        return mix(mix(h.x,h.y,t.x),mix(h.z,h.w,t.x),t.y);
      }
      vec3 islandWindow(vec2 origin, vec3 ray) {
        vec3 sky = mix(vec3(0.93,0.90,0.77),vec3(0.24,0.61,0.85),smoothstep(-0.04,0.49,ray.y));
        vec2 clouds = ray.xz*2.7/max(0.09,ray.y);
        float haze = gateNoise(clouds)*0.68 + gateNoise(clouds*2.8)*0.32;
        sky = mix(sky,vec3(1.0,0.98,0.94),0.72*smoothstep(0.44,0.8,haze)*smoothstep(0.03,0.25,ray.y));
        sky += vec3(1.0,0.79,0.38)*0.48*pow(max(dot(ray,normalize(vec3(-0.28,0.21,1.0))),0.0),60.0);
        float width = max(0.001,fwidth(ray.y));
        vec3 color = sky;
        for (int i=0;i<3;i++) {
          float layer = float(i);
          float distance = 115.0/(1.0+2.7*layer);
          float u = (origin.x + ray.x*distance/max(0.03,ray.z))/distance;
          float h = 0.19 - layer*0.095 + 0.12*sin(5.0*u+layer*2.1);
          h += 0.12*(gateNoise(vec2(u*19.0,layer)) - 0.5);
          h += (0.023+0.009*layer)*gateNoise(vec2(u*97.0,layer));
          vec3 ridge = mix(vec3(0.49,0.66,0.72),vec3(0.085,0.29,0.23),layer*0.5);
          ridge += 0.055*gateNoise(vec2(u*47.0,ray.y*21.0));
          float above = ray.y + (origin.y/distance-h)*ray.z;
          color = mix(ridge,color,smoothstep(-width,width,above));
        }
        vec2 ground = vec2(origin.x,0.0)+ray.xz*origin.y/max(0.001,-ray.y);
        float z = ground.y;
        float grass = 0.7*gateNoise(ground*1.35)+0.3*gateNoise(ground*13.0);
        vec3 meadow = mix(vec3(0.22,0.36,0.15),vec3(0.69,0.76,0.33),grass);
        float path = abs(ground.x-0.18*z*sin(0.43*z));
        meadow = mix(vec3(0.72,0.61,0.44)*(0.8+0.3*grass),meadow,smoothstep(0.52,0.77,path+0.19*grass));
        float surf = gateNoise(ground*vec2(0.7,6.0));
        vec3 sea = mix(vec3(0.08,0.49,0.56),vec3(0.54,0.81,0.82),surf);
        vec3 terrain = mix(meadow,sea,smoothstep(8.0,9.0,z+1.6*sin(ground.x*0.6)));
        return mix(color,terrain,(1.0-smoothstep(-0.13,-0.05,ray.y))*(1.0-smoothstep(16.0,23.0,z)));
      }
      vec3 labWindow(vec2 origin, vec3 ray) {
        vec3 o = vec3(origin.x,origin.y-2.4,0.0);
        vec3 t = (vec3(5.6,2.4,20.0)-sign(ray)*o)/max(abs(ray),vec3(0.0001));
        float depth = min(t.x,min(t.y,t.z));
        vec3 hit = o + ray*depth;
        bool floorOrCeiling = t.y<=min(t.x,t.z);
        vec2 panel = floorOrCeiling ? hit.xz : (t.x<t.z ? hit.zy : hit.xy);
        vec2 seam = abs(fract(panel*0.5)-0.5);
        vec2 aa = clamp(fwidth(panel)*0.5,vec2(0.002),vec2(0.15));
        vec2 tile = smoothstep(vec2(0.493)-aa,vec2(0.493)+aa,seam);
        float rib = abs(fract(hit.z*0.25)-0.5);
        float strip = abs(abs(hit.x)-2.1);
        float pool = exp(-1.3*strip*strip)*(0.45+0.55*smoothstep(0.06,0.29,rib));
        vec3 wall = vec3(0.22,0.27,0.30) + vec3(0.24,0.27,0.27)*pool;
        if (floorOrCeiling) {
          wall += vec3(0.20,0.22,0.23)*pool;
          if(hit.y>0.0) wall += vec3(0.98,0.95,0.87)*(1.0-smoothstep(0.11,0.16,strip))*smoothstep(0.03,0.06,rib);
          else wall += vec3(0.92,0.54,0.13)*(1.0-smoothstep(0.02,0.065,abs(abs(hit.x)-1.45)));
        } else {
          float glazing = 1.0-smoothstep(1.1,1.15,abs(hit.y-0.15));
          wall = mix(wall,vec3(0.09,0.18,0.21)+vec3(0.17,0.38,0.47)*pool,glazing);
          float post = t.x<t.z ? rib : abs(fract(hit.x*0.25)-0.5);
          wall += vec3(0.94,0.63,0.26)*(1.0-smoothstep(0.012,0.035,post));
          wall += vec3(0.5,0.7,0.83)*exp(-25.0*abs(hit.y+1.14));
        }
        wall *= 1.0-0.28*max(tile.x,tile.y);
        return mix(wall,vec3(0.5,0.61,0.67),depth*0.013);
      }
      vec3 gateWindow(vec2 uv, vec3 worldPoint, vec3 eyePoint, float band) {
        vec2 p = uv-vec2(8.0*band,0.0);
        vec2 dx = dFdx(uv), dy = dFdy(uv);
        float handed = sign(dx.x*dy.y-dy.x*dx.y);
        vec3 right = normalize((dFdx(worldPoint)*dy.y-dFdy(worldPoint)*dx.y)*handed);
        vec3 up = normalize((dFdy(worldPoint)*dx.x-dFdx(worldPoint)*dy.x)*handed);
        vec3 view = normalize(worldPoint-eyePoint);
        vec3 ray = vec3(dot(view,right),dot(view,up),abs(dot(view,cross(right,up))));
        float edge = max(0.0,min(p.y,1.05-length(vec2(p.x,max(0.0,p.y-2.0)))));
        vec3 through = band<8.5 ? islandWindow(p,ray) : labWindow(p,ray);
        vec3 tint = band<8.5 ? vec3(0.17,0.94,0.80) : vec3(1.0,0.62,0.18);
        return through*(0.78+0.22*smoothstep(0.0,0.23,edge)) +
               tint*(0.62*exp(-49.0*edge)+0.18*exp(-9.0*edge)+0.10*pow(1.0-ray.z,4.0));
      }
      float fastSunlight(vec3 L, vec3 worldPoint) {
        vec3 plane = cross(dFdx(worldPoint),dFdy(worldPoint));
        plane = dot(plane,plane)>1e-14 ? normalize(plane) : L;
        if (dot(plane,L)<0.0) plane = -plane;
        float facing = clamp(dot(plane,L),0.0,1.0);
        float extent = sunFilter.x;
        vec3 row = vec3(sunProjection[0].x,sunProjection[1].x,sunProjection[2].x);
        float texel = 2.0/(extent*max(length(row),1e-8));
        vec3 offset = plane*texel*(0.35+1.1*sqrt(1.0-facing*facing));
        vec3 p = (sunProjection*vec4(worldPoint+offset,1.0)).xyz;
        float edge = max(max(abs(p.x),abs(p.y)),abs(p.z));
        if (edge >= 1.0) return 1.0;
        p = p*0.5+0.5;
        vec2 gradient = (mat3(sunProjection)*plane).xy * (0.125*texel/max(facing,0.12));
        float bias = (0.21+0.18*(1.0-facing))/(4.0*extent);
        vec2 center = p.xy*extent;
        vec2 a = floor(center - 0.5), t = fract(center - 0.5);
        float d = p.z - bias;
        vec2 sz = vec2(extent);
        float c00 = sunCompare(0,0,sz,a,center,d,gradient);
        float c10 = sunCompare(0,0,sz,a+vec2(1.0,0.0),center,d,gradient);
        float c01 = sunCompare(0,0,sz,a+vec2(0.0,1.0),center,d,gradient);
        float c11 = sunCompare(0,0,sz,a+vec2(1.0,1.0),center,d,gradient);
        float vis = mix(mix(c00,c10,t.x),mix(c01,c11,t.x),t.y);
        return mix(vis,1.0,smoothstep(0.91,1.0,edge));
      }
      #endif
      void main() {
        #ifdef NY_SCENE
        float band = floor((coords.x+4.0)/8.0);
        if (effect && (band==8.0 || band==9.0)) {
          outColor = vec4(gateWindow(coords,world,eye,band),1.0);
          return;
        }
        #endif
        outColor = useInstColor ? paint : baseColor*paint;
        float visibility = 1.0;
        if(lit) {
          vec3 n = dot(surfaceNormal,surfaceNormal)>1e-10 ? normalize(surfaceNormal)
                       : normalize(cross(dFdx(world),dFdy(world)));
          if(dot(n,eye-world)<0.0) n = -n;
          #ifdef NY_SCENE
          if(sunFilter.x>0.0) visibility = fastShadow ? fastSunlight(sun.xyz,world) : sunlight(sun.xyz,world);
          #endif
          vec3 ambient = mix(vec3(0.16,0.14,0.11),vec3(0.39,0.46,0.55),0.5+0.5*n.y);
          vec3 daylight = vec3(1.0,0.94,0.855)*max(dot(n,sun.xyz),0.0)*sun.w*0.31831;
          vec3 linear = outColor.rgb*(ambient+daylight*visibility);
          vec3 h = max(linear-0.68,vec3(0.0));
          linear = min(linear,vec3(0.68))+h/(1.0+h/0.32);
          outColor.rgb = mix(12.92*linear,1.055*pow(linear,vec3(1.0/2.4))-0.055,
                             step(vec3(0.0031308),linear));
        }
        // Single-sample receiver lighting for the browser. The survey
        // draw opts in for this frame only, including its unlit effects.
        if (liquid.z>0.0 && world.y<liquid.x) {
          float h = liquid.x-world.y;
          vec3 lane = -refract(-sun.xyz,vec3(0,1,0),0.7502);
          vec2 pos = world.xz + h*lane.xz/max(0.35,lane.y);
          vec2 wave = pos*2.7 + 0.69*sin(pos.yx*3.1+liquid.y);
          float caustic = max(0.0,1.0-3.8*abs(sin(wave.x)+cos(wave.y)));
          vec3 light = outColor.rgb*(1.0+liquid.w*visibility*caustic*caustic*smoothstep(0.0,0.25,sun.y)*exp(-h*.12));
          float wet = length(world-eye)*min(1.0,h/max(0.001,eye.y-world.y));
          vec3 glow = mix(vec3(.012,.14,.39),vec3(.045,.78,.83),exp(-.19*h));
          outColor.rgb = mix(glow,light,exp(-liquid.z*wet*vec3(.105,.078,.073)));
        }
      }`);
    const linkProg = (v, f) => {
      const p = gl.createProgram();
      gl.attachShader(p, v); gl.attachShader(p, f); gl.linkProgram(p);
      if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(p));
      return p;
    };
    const prog = linkProg(vs, fs);
    const instProg = linkProg(instVS, fs);
    const unlitProg = linkProg(unlitVS, unlitFS);
    const unlitInstProg = linkProg(unlitInstVS, unlitFS);
    const depthFS = shader(gl.FRAGMENT_SHADER, "#version 300 es\nprecision highp float; void main(){}");
    const depthProgram = linkProg(depthVS, depthFS);
    const depthInstProgram = linkProg(depthInstVS, depthFS);
    gl.deleteShader(vs); gl.deleteShader(instVS); gl.deleteShader(unlitVS); gl.deleteShader(unlitInstVS);
    gl.deleteShader(depthVS); gl.deleteShader(depthInstVS);
    gl.deleteShader(fs); gl.deleteShader(unlitFS); gl.deleteShader(depthFS);
    const points = new Float32Array([
      -1,-1, 1, 1,-1, 1, 1, 1, 1, -1,-1, 1, 1, 1, 1, -1, 1, 1,
       1,-1,-1,-1,-1,-1,-1, 1,-1, 1,-1,-1,-1, 1,-1, 1, 1,-1,
      -1,-1,-1,-1,-1, 1,-1, 1, 1,-1,-1,-1,-1, 1, 1,-1, 1,-1,
       1,-1, 1, 1,-1,-1, 1, 1,-1, 1,-1, 1, 1, 1,-1, 1, 1, 1,
      -1, 1, 1, 1, 1, 1, 1, 1,-1,-1, 1, 1, 1, 1,-1,-1, 1,-1,
      -1,-1,-1, 1,-1,-1, 1,-1, 1,-1,-1,-1, 1,-1, 1,-1,-1, 1,
    ]);
    const cube = gl.createVertexArray();
    gl.bindVertexArray(cube);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, points, gl.STATIC_DRAW);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 0, 0);
    const triangles = gl.createVertexArray();
    gl.bindVertexArray(triangles);
    gl.enableVertexAttribArray(0);
    const locations = program => {
      const result = {program};
      for (const name of ["model","viewProjection","mvp","origin","scale","effect","shadowPass",
                          "eye","baseColor","sun","liquid","sunProjection","sunFilter","sunMap","lit","fastShadow","useInstColor"])
        result[name] = gl.getUniformLocation(program,name);
      return result;
    };
    const colorLoc = locations(prog);
    const colorInstLoc = locations(instProg);
    gl.useProgram(prog); if (colorLoc.useInstColor) gl.uniform1i(colorLoc.useInstColor, 0);
    gl.useProgram(instProg); if (colorInstLoc.useInstColor) gl.uniform1i(colorInstLoc.useInstColor, 1);
    gl.useProgram(null);
    gl.bindVertexArray(null);
    const identity = new Float32Array([1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]);
    let isSoftware = false;
    try {
      const ext = gl.getExtension("WEBGL_debug_renderer_info");
      const rendererName = String((ext ? gl.getParameter(ext.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER)) || "");
      isSoftware = /swiftshader|llvmpipe|software/i.test(rendererName);
    } catch (_) {}
    // A small directional sky for outdoor scenes on the WebGL path.
    // Reconstruct rays at the three vertices, including camera pitch.
    const sky = renderOptions.outdoorSky ? locations(linkProg(
      shader(gl.VERTEX_SHADER, `#version 300 es
        uniform mat4 viewProjection;
        out vec3 ray;
        void main(){
          vec2 p = vec2(gl_VertexID == 1 ? 3.0 : -1.0, gl_VertexID == 2 ? 3.0 : -1.0);
          mat4 m = transpose(viewProjection);
          ray = inverse(transpose(mat3(m[0].xyz,m[1].xyz,m[3].xyz))) * vec3(p,1);
          gl_Position = vec4(p,1,1);
        }`),
      shader(gl.FRAGMENT_SHADER, `#version 300 es
        precision highp float;
        in vec3 ray;
        uniform vec4 sun;
        out vec4 color;
        void main(){
          vec3 d=normalize(ray);
          vec3 air=mix(vec3(.81,.89,.98),vec3(.27,.54,.88),sqrt(max(d.y,0.)));
          float glare=pow(max(dot(d,sun.xyz),0.),64.);
          color=vec4(air+vec3(.48,.37,.22)*glare,1.);
        }`))) : null;
    return { cube, triangles, sky,
      color: colorLoc, colorInst: colorInstLoc,
      unlit: locations(unlitProg), unlitInst: locations(unlitInstProg),
      depth: locations(depthProgram), depthInst: locations(depthInstProgram),
      stream: gl.createBuffer(), indices: gl.createBuffer(), instanceBuf: gl.createBuffer(),
      instanceBufCap: 0,
      vertices: new Uint8Array(0), elements: new Uint8Array(0),
      instF32: new Float32Array(2048), batchIdx: new Int32Array(256),
      commands: [], opaqueOrder: [], alphaOrder: [],
      count: 0, shadow: null, isSoftware,
      meshCache: new Map(), geomCache: new Map(), streamCache: new Map(),
      streamSeenPrev: new Set(), streamSeenCur: new Set(),
      frameDraws: new Map(), frameDrawPool: [], frameDrawPoolUsed: 0, nextMeshId: 0,
      packBuf: new Uint8Array(0), packU32: new Uint32Array(0),
      mvp: new Float32Array(16), lastVp: new Float32Array(16),
      lastShadowHash: null, lastShadowSize: 0,
      frameId: 0,
      sunlight: new Float32Array([-0.42,0.74,0.52,2.25]), liquid: new Float32Array(4),
      diameter: 0.53, identity, model: identity.slice(),
      clearColor: null,
      vp: identity.slice(), cameraPosition: new Float32Array([0, 0, 4]), active: false, drawn: false };
  }

  function makeDepthTarget(size) {
    const map = gl.createTexture(), fbo = gl.createFramebuffer();
    gl.activeTexture(gl.TEXTURE1);
    gl.bindTexture(gl.TEXTURE_2D,map);
    gl.texStorage2D(gl.TEXTURE_2D,1,gl.DEPTH_COMPONENT24,size,size);
    gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE);
    gl.bindFramebuffer(gl.FRAMEBUFFER,fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER,gl.DEPTH_ATTACHMENT,gl.TEXTURE_2D,map,0);
    gl.drawBuffers([gl.NONE]);
    gl.readBuffer(gl.NONE);
    const ok = gl.checkFramebufferStatus(gl.FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE;
    gl.bindFramebuffer(gl.FRAMEBUFFER,null);
    gl.bindTexture(gl.TEXTURE_2D,null);
    gl.activeTexture(gl.TEXTURE0);
    if (!ok) {
      gl.deleteTexture(map); gl.deleteFramebuffer(fbo);
      return null;
    }
    return { map, fbo };
  }

  function sunTarget(r) {
    if (r.shadow !== null) return r.shadow;
    // A software rasterizer scales with depth texels as well as colour
    // pixels. Keep high resolution for hardware and non-game fixtures.
    const maxShadow = r.isSoftware ? (renderOptions.softwarePixels ? 512 : 1024) : 2048;
    const size = Math.min(maxShadow,gl.getParameter(gl.MAX_TEXTURE_SIZE));
    const live = makeDepthTarget(size);
    if (!live) return r.shadow = false;
    const stat = makeDepthTarget(size);
    if (!stat) {
      gl.deleteTexture(live.map); gl.deleteFramebuffer(live.fbo);
      return r.shadow = false;
    }
    return r.shadow = {size,map:live.map,fbo:live.fbo,staticMap:stat.map,staticFbo:stat.fbo,
      activeMap:live.map,matrix:new Float32Array(16)};
  }

  function projectSun(r, target) {
    // Same 4:1 depth span and stable, texel-snapped orthographic basis as GL.
    const sl = r.sunlight, x = sl[0], y = sl[1], z = sl[2], length = Math.hypot(x, z);
    const u = length>1e-5 ? z/length : 1, w = length>1e-5 ? -x/length : 0;
    const m = target.matrix, half = target.size/2;
    const radius = renderOptions.shadowRadius || 12;
    const invR = 1 / radius, invZ = 1 / (4 * radius);
    const cx = r.cameraPosition[0], cy = r.cameraPosition[1], cz = r.cameraPosition[2];
    const r00 = u * invR, r01 = 0, r02 = w * invR;
    const r10 = (y*w) * invR, r11 = (z*u - x*w) * invR, r12 = (-y*u) * invR;
    const r20 = (-x) * invZ, r21 = (-y) * invZ, r22 = (-z) * invZ;
    m[0]=r00; m[1]=r10; m[2]=r20; m[3]=0;
    m[4]=r01; m[5]=r11; m[6]=r21; m[7]=0;
    m[8]=r02; m[9]=r12; m[10]=r22; m[11]=0;
    const s0 = -(r00*cx + r01*cy + r02*cz);
    const s1 = -(r10*cx + r11*cy + r12*cz);
    const s2 = -(r20*cx + r21*cy + r22*cz);
    m[12] = Math.round(s0 * half) / half;
    m[13] = Math.round(s1 * half) / half;
    m[14] = Math.round(s2 * 4096) / 4096;
    m[15] = 1;
  }

  function setDefaultVp(r) {
    const x = r.cameraPosition[0], y = r.cameraPosition[1], z = r.cameraPosition[2];
    const f = 1 / Math.tan(Math.PI/3);
    const sx = f * canvas.height / Math.max(1, canvas.width);
    const vp = r.vp;
    vp[0]=sx; vp[1]=0; vp[2]=0; vp[3]=0;
    vp[4]=0; vp[5]=f; vp[6]=0; vp[7]=0;
    vp[8]=0; vp[9]=0; vp[10]=-1.0001; vp[11]=-1;
    vp[12]=-x*sx; vp[13]=-y*f; vp[14]=z*1.0001-0.10001; vp[15]=z;
  }

  function flushPendingWebMeshes(memoryRef) {
    if (!memoryRef || !memoryRef._drawStatePtr || !webgl3d || !webgl3d.active) return;
    ny.u8(memoryRef);
    const u32 = memoryRef._u32;
    const ds = memoryRef._drawStatePtr >>> 2;
    const count = u32[ds + 1];
    if (!count) return;
    const bufPtr = u32[ds + 2];
    u32[ds + 1] = 0;
    if (!bufPtr) return;
    const f32 = memoryRef._f32;
    const model = webgl3d.model;
    let base32 = bufPtr >>> 2;
    for (let i = 0; i < count; i++, base32 += 22) {
      for (let k = 0; k < 16; k++) model[k] = f32[base32 + k];
      drawTriangles(
        memoryRef,
        u32[base32 + 16],
        u32[base32 + 17],
        3,
        u32[base32 + 18],
        u32[base32 + 19],
        u32[base32 + 20],
        u32[base32 + 21]
      );
    }
  }

  function beginWebgl3d(memoryRef) {
    if (!gl || !webgl3d || gl.isContextLost()) return false;
    const r = webgl3d;
    if (r.active) { flushPendingWebMeshes(memoryRef); endWebgl3d(memoryRef); }
    r.frameId++;
    if (memoryRef && memoryRef._drawStatePtr) {
      ny.u8(memoryRef);
      const u32 = memoryRef._u32;
      const ds = memoryRef._drawStatePtr >>> 2;
      u32[ds] = 1;
      u32[ds + 1] = 0;
      u32[ds + 3] = (u32[ds + 3] + 1) >>> 0;
    }
    r.liquid[0] = r.liquid[1] = r.liquid[2] = r.liquid[3] = 0;
    r.frameDraws.clear();
    r.frameDrawPoolUsed = 0;
    const prevSeen = r.streamSeenPrev;
    r.streamSeenPrev = r.streamSeenCur;
    prevSeen.clear();
    r.streamSeenCur = prevSeen;
    r.count = r.vertexBytes = r.indexBytes = 0;
    r.receivers = false;
    gl.viewport(0, 0, canvas.width, canvas.height);
    // Commit the background and earlier 2D layers before starting the depth
    // pass. Later CPU drawing goes into a transparent overlay.
    const surface = memoryRef.surface;
    if (surface) {
      const {start,w,h} = surface;
      const pixels = ny.u8(memoryRef).subarray(start, start + w*h*4);
      if (surface.solidColor) {
        const sc = surface.solidColor;
        gl.clearColor(sc[0], sc[1], sc[2], sc[3]);
        gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
        if (!surface.pendingSolidFill) {
          pixels.fill(0);
        } else if (surface.prevDirtyBands) {
          const bands = surface.prevDirtyBands;
          for (let b = 0; b < bands.length; b++) {
            if (!bands[b]) continue;
            const r0 = b * 32, r1 = Math.min(h, r0 + 32);
            pixels.fill(0, r0 * w * 4, r1 * w * 4);
            bands[b] = 0;
          }
        } else if (surface.prevDirtyY1 > surface.prevDirtyY0) {
          const r0 = Math.max(0, surface.prevDirtyY0);
          const r1 = Math.min(h, surface.prevDirtyY1);
          if (r1 > r0) pixels.fill(0, r0 * w * 4, r1 * w * 4);
        }
        surface.solidColor = null;
        surface.pendingSolidFill = false;
        surface.cleanAfter3d = true;
        surface.dirtyY0 = h;
        surface.dirtyY1 = 0;
        if (surface.dirtyBands) surface.dirtyBands.fill(0);
        r.active = r.drawn = true;
        r.model.set(r.identity);
        setDefaultVp(r);
        gl.enable(gl.DEPTH_TEST);
        gl.depthMask(true);
        gl.depthFunc(gl.LEQUAL);
        framePresented = true;
        setDataset("framePixels", "1");
        return true;
      }
      if (surface.dirtyY1 > surface.dirtyY0) {
        present(pixels,w,h,true,surface);
        if (surface.dirtyBands) {
          const bands = surface.dirtyBands;
          for (let b = 0; b < bands.length; b++) {
            if (!bands[b]) continue;
            const r0 = b * 32, r1 = Math.min(h, r0 + 32);
            pixels.fill(0, r0 * w * 4, r1 * w * 4);
            bands[b] = 0;
          }
        } else {
          const r0 = Math.max(0, surface.dirtyY0), r1 = Math.min(h, surface.dirtyY1);
          if (r1 > r0) pixels.fill(0, r0 * w * 4, r1 * w * 4);
        }
      } else {
        gl.clearColor(0, 0, 0, 1);
        gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
      }
      surface.cleanAfter3d = true;
      surface.dirtyY0 = h;
      surface.dirtyY1 = 0;
    } else {
      present(null, stage.width, stage.height, true);
      ctx.clearRect(0, 0, stage.width, stage.height);
    }
    r.active = r.drawn = true;
    r.model.set(r.identity);
    // Older builds don't submit a view-projection matrix.
    setDefaultVp(r);
    gl.enable(gl.DEPTH_TEST);
    gl.depthMask(true);
    gl.depthFunc(gl.LEQUAL);
    gl.clear(gl.DEPTH_BUFFER_BIT);
    return true;
  }

  // Copy submitted spans before Ny can reuse or free them. One vertex upload
  // and one index upload serve both passes, even for many small mesh parts.
  function appendSpan(r,key,offset,bytes,start,n) {
    if (r[key].length < offset+n) {
      const data = new Uint8Array(Math.max(4096,offset+n,r[key].length*2));
      data.set(r[key]);
      r[key] = data;
    }
    r[key].set(bytes.subarray(start,start+n),offset);
  }

  function command(r) {
    const cmd = r.commands[r.count++] ??= {model:new Float32Array(16),vp:new Float32Array(16)};
    cmd.model.set(r.model);
    cmd.vp.set(r.vp);
    return cmd;
  }

  function drawCube(x,y,z,size,channels) {
    const r = webgl3d;
    if (!r?.active) return false;
    const cmd = command(r);
    cmd.cube = true; cmd.mesh = null;
    cmd.x = x; cmd.y = y; cmd.z = z; cmd.scale = size * 0.5;
    cmd.count = 36; cmd.indexed = false; cmd.wide = false;
    cmd.vbo = null; cmd.ibo = null; cmd.vertexOffset = 0; cmd.indexOffset = 0;
    cmd.cr = channels[0]; cmd.cg = channels[1]; cmd.cb = channels[2]; cmd.ca = channels[3];
    cmd.rawColor = -1;
    cmd.translucent = channels[3] < 0.999;
    cmd.lit = false; cmd.effect = false; cmd.vertexColor = false;
    cmd.sortKey = 0;
    return true;
  }

  function sampleSpanHash(dv, start, len) {
    if (len < 4) return len;
    const words = len >>> 2;
    const a = dv.getUint32(start, true);
    const b = dv.getUint32(start + ((words / 3) | 0) * 4, true);
    const c = dv.getUint32(start + (((words * 2) / 3) | 0) * 4, true);
    const d = dv.getUint32(start + (words - 1) * 4, true);
    let h = (len ^ 0x811c9dc5) | 0;
    h = Math.imul(h ^ a, 0x01000193);
    h = Math.imul(h ^ b, 0x01000193);
    h = Math.imul(h ^ c, 0x01000193);
    h = Math.imul(h ^ d, 0x01000193);
    return h >>> 0;
  }

  function mulMat4(out, a, b) {
    const a00=a[0],a10=a[1],a20=a[2],a30=a[3];
    const a01=a[4],a11=a[5],a21=a[6],a31=a[7];
    const a02=a[8],a12=a[9],a22=a[10],a32=a[11];
    const a03=a[12],a13=a[13],a23=a[14],a33=a[15];
    for (let j=0;j<16;j+=4) {
      const b0=b[j], b1=b[j+1], b2=b[j+2], b3=b[j+3];
      out[j]   = a00*b0 + a01*b1 + a02*b2 + a03*b3;
      out[j+1] = a10*b0 + a11*b1 + a12*b2 + a13*b3;
      out[j+2] = a20*b0 + a21*b1 + a22*b2 + a23*b3;
      out[j+3] = a30*b0 + a31*b1 + a32*b2 + a33*b3;
    }
  }

  function aabbInFrustum(mvp, cx, cy, cz, ex, ey, ez, zeroToOneZ) {
    if (!Number.isFinite(ex)) return true;
    const tx = mvp[0]*cx + mvp[4]*cy + mvp[8]*cz + mvp[12];
    const ty = mvp[1]*cx + mvp[5]*cy + mvp[9]*cz + mvp[13];
    const tz = mvp[2]*cx + mvp[6]*cy + mvp[10]*cz + mvp[14];
    const tw = mvp[3]*cx + mvp[7]*cy + mvp[11]*cz + mvp[15];
    const rx = Math.abs(mvp[0])*ex + Math.abs(mvp[4])*ey + Math.abs(mvp[8])*ez;
    const ry = Math.abs(mvp[1])*ex + Math.abs(mvp[5])*ey + Math.abs(mvp[9])*ez;
    const rz = Math.abs(mvp[2])*ex + Math.abs(mvp[6])*ey + Math.abs(mvp[10])*ez;
    const rw = Math.abs(mvp[3])*ex + Math.abs(mvp[7])*ey + Math.abs(mvp[11])*ez;
    const wMax = tw + rw;
    if (zeroToOneZ && wMax <= 0) return false;
    const eps = 1e-3 * (Math.abs(wMax) + 1);
    if (tx + rx < -wMax - eps || tx - rx > wMax + eps) return false;
    if (ty + ry < -wMax - eps || ty - ry > wMax + eps) return false;
    if (tz + rz < (zeroToOneZ ? -eps : -wMax - eps) || tz - rz > wMax + eps) return false;
    return true;
  }

  function eqBytes(a, b) {
    if (a.length !== b.length) return false;
    const len = a.length;
    if ((a.byteOffset & 3) === 0 && (b.byteOffset & 3) === 0 && len >= 16) {
      const w = len >>> 2;
      const ua = new Uint32Array(a.buffer, a.byteOffset, w);
      const ub = new Uint32Array(b.buffer, b.byteOffset, w);
      for (let i = 0; i < w; i++) if (ua[i] !== ub[i]) return false;
      for (let i = w << 2; i < len; i++) if (a[i] !== b[i]) return false;
      return true;
    }
    for (let i = 0; i < len; i++) if (a[i] !== b[i]) return false;
    return true;
  }

  function hashBytesFull(bytes, start, len) {
    let h1 = (len ^ 0x811c9dc5) | 0, h2 = (len ^ 0x9e3779b9) | 0;
    const words = len >>> 2;
    if (((bytes.byteOffset + start) & 3) === 0) {
      const u32 = new Uint32Array(bytes.buffer, bytes.byteOffset + start, words);
      for (let i = 0; i < words; i++) {
        const w = u32[i];
        h1 = Math.imul(h1 ^ w, 0x01000193);
        h2 = Math.imul(h2 + w, 0x85ebca6b);
      }
    } else {
      for (let i = 0; i < len; i++) {
        const b = bytes[start + i];
        h1 = Math.imul(h1 ^ b, 0x01000193);
        h2 = Math.imul(h2 + b, 0x85ebca6b);
      }
      return ((h1 >>> 0) + ":" + (h2 >>> 0));
    }
    for (let i = words << 2; i < len; i++) {
      const b = bytes[start + i];
      h1 = Math.imul(h1 ^ b, 0x01000193);
      h2 = Math.imul(h2 + b, 0x85ebca6b);
    }
    return ((h1 >>> 0) + ":" + (h2 >>> 0));
  }

  function packMesh36(r, bytes, start, count) {
    const outBytes = count * 36;
    if (r.packBuf.length < outBytes) {
      const cap = Math.max(4096, outBytes, r.packBuf.length * 2);
      const ab = new ArrayBuffer(cap);
      r.packBuf = new Uint8Array(ab);
      r.packU32 = new Uint32Array(ab);
    }
    let minX = Infinity, minY = Infinity, minZ = Infinity;
    let maxX = -Infinity, maxY = -Infinity, maxZ = -Infinity;
    let h1 = (count ^ 0x811c9dc5) | 0;
    let h2 = (count ^ 0x9e3779b9) | 0;
    const dst = r.packU32;
    if ((start & 3) === 0 && (bytes.byteOffset & 3) === 0) {
      const srcU32 = new Uint32Array(bytes.buffer, bytes.byteOffset + start, count * 16);
      const srcF32 = new Float32Array(bytes.buffer, bytes.byteOffset + start, count * 16);
      for (let i = 0; i < count; i++) {
        const s = i << 4;
        const d = i * 9;
        const x = srcF32[s], y = srcF32[s + 1], z = srcF32[s + 2];
        if (x < minX) minX = x; if (x > maxX) maxX = x;
        if (y < minY) minY = y; if (y > maxY) maxY = y;
        if (z < minZ) minZ = z; if (z > maxZ) maxZ = z;
        const w0 = srcU32[s], w1 = srcU32[s+1], w2 = srcU32[s+2];
        const w3 = srcU32[s+3], w4 = srcU32[s+4], w5 = srcU32[s+5];
        const w6 = srcU32[s+6], w7 = srcU32[s+7], w8 = srcU32[s+8];
        dst[d] = w0; dst[d+1] = w1; dst[d+2] = w2;
        dst[d+3] = w3; dst[d+4] = w4; dst[d+5] = w5;
        dst[d+6] = w6; dst[d+7] = w7; dst[d+8] = w8;
        h1 = Math.imul(h1 ^ w0 ^ w3 ^ w6, 0x01000193);
        h1 = Math.imul(h1 ^ w1 ^ w4 ^ w7, 0x01000193);
        h1 = Math.imul(h1 ^ w2 ^ w5 ^ w8, 0x01000193);
        h2 = Math.imul((h2 + w0 + w5) ^ w8, 0x85ebca6b);
      }
    } else {
      const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
      for (let i = 0; i < count; i++) {
        const s = start + (i << 6);
        const d = i * 9;
        const x = dv.getFloat32(s, true), y = dv.getFloat32(s + 4, true), z = dv.getFloat32(s + 8, true);
        if (x < minX) minX = x; if (x > maxX) maxX = x;
        if (y < minY) minY = y; if (y > maxY) maxY = y;
        if (z < minZ) minZ = z; if (z > maxZ) maxZ = z;
        for (let k = 0; k < 9; k++) {
          const w = dv.getUint32(s + k * 4, true);
          dst[d + k] = w;
          h1 = Math.imul(h1 ^ w, 0x01000193);
          h2 = Math.imul(h2 + w, 0x85ebca6b);
        }
      }
    }
    const valid = Number.isFinite(minX) && Number.isFinite(maxX) &&
      Number.isFinite(minY) && Number.isFinite(maxY) &&
      Number.isFinite(minZ) && Number.isFinite(maxZ);
    return {
      data: r.packBuf.subarray(0, outBytes),
      h1: h1 >>> 0,
      h2: h2 >>> 0,
      cx: valid ? (minX + maxX) * 0.5 : 0,
      cy: valid ? (minY + maxY) * 0.5 : 0,
      cz: valid ? (minZ + maxZ) * 0.5 : 0,
      ex: valid ? (maxX - minX) * 0.5 : Infinity,
      ey: valid ? (maxY - minY) * 0.5 : Infinity,
      ez: valid ? (maxZ - minZ) * 0.5 : Infinity,
    };
  }

  function createMeshVaos(vbo, ibo, vcEnabled) {
    const depthVao = gl.createVertexArray();
    gl.bindVertexArray(depthVao);
    gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 36, 0);
    if (ibo) gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, ibo);

    const colorVao = gl.createVertexArray();
    gl.bindVertexArray(colorVao);
    gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 36, 0);
    if (vcEnabled) gl.enableVertexAttribArray(1);
    else gl.disableVertexAttribArray(1);
    gl.vertexAttribPointer(1, 4, gl.UNSIGNED_BYTE, true, 36, 20);
    gl.enableVertexAttribArray(2);
    gl.vertexAttribPointer(2, 2, gl.FLOAT, false, 36, 12);
    gl.enableVertexAttribArray(3);
    gl.vertexAttribPointer(3, 3, gl.FLOAT, false, 36, 24);
    if (ibo) gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, ibo);

    gl.bindVertexArray(null);
    return { depthVao, colorVao };
  }

  function ensureMeshInstDepthVao(r, mesh) {
    if (mesh.instDepthVao) return mesh.instDepthVao;
    const vao = gl.createVertexArray();
    gl.bindVertexArray(vao);
    gl.bindBuffer(gl.ARRAY_BUFFER, mesh.vbo);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 36, 0);
    gl.bindBuffer(gl.ARRAY_BUFFER, r.instanceBuf);
    for (let k = 0; k < 4; k++) {
      gl.enableVertexAttribArray(4 + k);
      gl.vertexAttribPointer(4 + k, 4, gl.FLOAT, false, 64, k * 16);
      gl.vertexAttribDivisor(4 + k, 1);
    }
    if (mesh.ibo) gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, mesh.ibo);
    gl.bindVertexArray(null);
    mesh.instDepthVao = vao;
    return vao;
  }

  function ensureMeshInstColorVao(r, mesh, vcEnabled) {
    if (!mesh.instColorVao) {
      const vao = gl.createVertexArray();
      gl.bindVertexArray(vao);
      gl.bindBuffer(gl.ARRAY_BUFFER, mesh.vbo);
      gl.enableVertexAttribArray(0);
      gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 36, 0);
      if (vcEnabled) gl.enableVertexAttribArray(1);
      else gl.disableVertexAttribArray(1);
      gl.vertexAttribPointer(1, 4, gl.UNSIGNED_BYTE, true, 36, 20);
      gl.enableVertexAttribArray(2);
      gl.vertexAttribPointer(2, 2, gl.FLOAT, false, 36, 12);
      gl.enableVertexAttribArray(3);
      gl.vertexAttribPointer(3, 3, gl.FLOAT, false, 36, 24);
      gl.bindBuffer(gl.ARRAY_BUFFER, r.instanceBuf);
      for (let k = 0; k < 4; k++) {
        gl.enableVertexAttribArray(4 + k);
        gl.vertexAttribPointer(4 + k, 4, gl.FLOAT, false, 80, k * 16);
        gl.vertexAttribDivisor(4 + k, 1);
      }
      gl.enableVertexAttribArray(8);
      gl.vertexAttribPointer(8, 4, gl.FLOAT, false, 80, 64);
      gl.vertexAttribDivisor(8, 1);
      if (mesh.ibo) gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, mesh.ibo);
      gl.bindVertexArray(null);
      mesh.instColorVao = vao;
      mesh.instVcEnabled = vcEnabled;
    }
    return mesh.instColorVao;
  }

  function lookupMeshCache(cache, start, n, ib, ni, wide) {
    const bucket = cache.get(start);
    if (!bucket) return null;
    if (!Array.isArray(bucket)) {
      return bucket.n === n && bucket.ib === ib && bucket.ni === ni && bucket.wide === wide ? bucket : null;
    }
    for (let i = 0; i < bucket.length; i++) {
      const e = bucket[i];
      if (e.n === n && e.ib === ib && e.ni === ni && e.wide === wide) return e;
    }
    return null;
  }

  function insertMeshCache(cache, start, entry) {
    const bucket = cache.get(start);
    if (!bucket) cache.set(start, entry);
    else if (Array.isArray(bucket)) bucket.push(entry);
    else cache.set(start, [bucket, entry]);
  }

  function deleteMeshResources(e) {
    if (e.geom) {
      const g = e.geom;
      if (--g.refCount > 0) return;
      if (g.geomKey && webgl3d) {
        const bucket = webgl3d.geomCache.get(g.geomKey);
        if (bucket === g) webgl3d.geomCache.delete(g.geomKey);
        else if (Array.isArray(bucket)) {
          const idx = bucket.indexOf(g);
          if (idx >= 0) bucket.splice(idx, 1);
          if (bucket.length === 0) webgl3d.geomCache.delete(g.geomKey);
          else if (bucket.length === 1) webgl3d.geomCache.set(g.geomKey, bucket[0]);
        }
      }
      e = g;
    }
    gl.deleteVertexArray(e.depthVao);
    gl.deleteVertexArray(e.colorVao);
    if (e.instDepthVao) gl.deleteVertexArray(e.instDepthVao);
    if (e.instColorVao) gl.deleteVertexArray(e.instColorVao);
    gl.deleteBuffer(e.vbo);
    if (e.ibo) gl.deleteBuffer(e.ibo);
  }

  function eqMat4(a, b) {
    for (let k = 0; k < 16; k++) if (a[k] !== b[k]) return false;
    return true;
  }

  function lookupOrCreateGeom(r, packed, bytes, ib, ni, ilen, wide, vertexColor) {
    const iKey = ni ? hashBytesFull(bytes, ib, ilen) : "0";
    const geomKey = packed.h1 + ":" + packed.h2 + ":" + (packed.data.length) + ":" + ni + ":" + (wide ? 1 : 0) + ":" + iKey;
    const ibView = ni ? bytes.subarray(ib, ib + ilen) : null;
    const bucket = r.geomCache.get(geomKey);
    if (bucket) {
      const arr = Array.isArray(bucket) ? bucket : [bucket];
      for (let i = 0; i < arr.length; i++) {
        const g = arr[i];
        if (eqBytes(g.packedBytes, packed.data) && (!ni || (g.indexBytes && eqBytes(g.indexBytes, ibView)))) {
          g.refCount++;
          return g;
        }
      }
    }
    const vbo = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
    gl.bufferData(gl.ARRAY_BUFFER, packed.data, gl.STATIC_DRAW);
    let ibo = null;
    if (ni) {
      ibo = gl.createBuffer();
      gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, ibo);
      gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, ibView, gl.STATIC_DRAW);
    }
    const { depthVao, colorVao } = createMeshVaos(vbo, ibo, vertexColor);
    const geom = {
      id: ++r.nextMeshId, vbo, ibo, depthVao, colorVao, vcEnabled: vertexColor,
      instDepthVao: null, instColorVao: null, instVcEnabled: false,
      vHash: packed.h1, iHash: ni ? (hashBytesFull(bytes, ib, ilen).length) : 0,
      lastShadowVHash: packed.h1, dynamicUntilFrame: 0,
      cx: packed.cx, cy: packed.cy, cz: packed.cz, ex: packed.ex, ey: packed.ey, ez: packed.ez,
      packedBytes: packed.data.slice(), indexBytes: ibView ? ibView.slice() : null,
      geomKey, refCount: 1,
    };
    if (!bucket) r.geomCache.set(geomKey, geom);
    else if (Array.isArray(bucket)) bucket.push(geom);
    else r.geomCache.set(geomKey, [bucket, geom]);
    return geom;
  }

  function createPrivateGeom(r, packed, bytes, ib, ni, ilen, vertexColor) {
    const vbo = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
    gl.bufferData(gl.ARRAY_BUFFER, packed.data, gl.DYNAMIC_DRAW);
    let ibo = null;
    if (ni) {
      ibo = gl.createBuffer();
      gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, ibo);
      gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, bytes.subarray(ib, ib + ilen), gl.STATIC_DRAW);
    }
    const { depthVao, colorVao } = createMeshVaos(vbo, ibo, vertexColor);
    return {
      id: ++r.nextMeshId, vbo, ibo, depthVao, colorVao, vcEnabled: vertexColor,
      instDepthVao: null, instColorVao: null, instVcEnabled: false,
      vHash: packed.h1, iHash: 0, lastShadowVHash: packed.h1, dynamicUntilFrame: 0,
      cx: packed.cx, cy: packed.cy, cz: packed.cz, ex: packed.ex, ey: packed.ey, ez: packed.ez,
      packedBytes: null, indexBytes: null, geomKey: null, refCount: 1,
    };
  }

  function drawTriangles(memoryRef,ptr,count,mode,indices=0,indexCount=0,flags=0,color=0xffffffff) {
    const r = webgl3d;
    if (!r?.active) return false;
    const start = Number(ptr), n = Number(count), length = n*64, bytes = ny.u8(memoryRef);
    const wide = !!(flags&1), ib = Number(indices), ni = Number(indexCount), ilen = ni*(wide?4:2);
    if(start<=0 || n<3 || length>bytes.length-start || ni<0 || (ni||n)%3 ||
       (ni && (ib<=0 || ilen>bytes.length-ib))) return false;
    const translucent = mode===1 || !!(flags&8);
    const effect = mode===1 || mode===2;
    const lit = mode===3 && !(flags&2);
    const vertexColor = mode!==3 || !!(flags&4);
    const cr = (color&255)/255, cg = ((color>>>8)&255)/255, cb = ((color>>>16)&255)/255, ca = (color>>>24)/255;
    let vbo = null, ibo = null, vertexOffset = 0, indexOffset = 0, mesh = null;
    if (mode === 3) {
      const dv = ny.dv(memoryRef);
      const vHash = sampleSpanHash(dv, start, length);
      const iHash = ni ? sampleSpanHash(dv, ib, ilen) : 0;
      let entry = lookupMeshCache(r.meshCache, start, n, ib, ni, wide);
      if (!entry) {
        const packed = packMesh36(r, bytes, start, n);
        const geom = lookupOrCreateGeom(r, packed, bytes, ib, ni, ilen, wide, vertexColor);
        entry = {
          geom, id: geom.id, start, n, ib, ni, wide,
          vbo: geom.vbo, ibo: geom.ibo, depthVao: geom.depthVao, colorVao: geom.colorVao,
          vcEnabled: geom.vcEnabled,
          vHash, iHash, vLen: length, iLen: ilen,
          cx: geom.cx, cy: geom.cy, cz: geom.cz, ex: geom.ex, ey: geom.ey, ez: geom.ez,
          lastShadowVHash: vHash, dynamicUntilFrame: 0, lastFrame: r.frameId,
        };
        insertMeshCache(r.meshCache, start, entry);
      } else {
        if (entry.vHash !== vHash) {
          const packed = packMesh36(r, bytes, start, n);
          if (entry.geom.refCount > 1 || entry.geom.geomKey) {
            // Detach from shared immutable geometry before mutating in place.
            deleteMeshResources({ geom: entry.geom });
            const priv = createPrivateGeom(r, packed, bytes, ib, ni, ilen, vertexColor);
            entry.geom = priv;
            entry.id = priv.id;
            entry.vbo = priv.vbo; entry.ibo = priv.ibo;
            entry.depthVao = priv.depthVao; entry.colorVao = priv.colorVao;
          } else {
            gl.bindBuffer(gl.ARRAY_BUFFER, entry.geom.vbo);
            gl.bufferSubData(gl.ARRAY_BUFFER, 0, packed.data);
            entry.geom.vHash = packed.h1;
            entry.geom.cx = packed.cx; entry.geom.cy = packed.cy; entry.geom.cz = packed.cz;
            entry.geom.ex = packed.ex; entry.geom.ey = packed.ey; entry.geom.ez = packed.ez;
          }
          entry.vHash = vHash;
          entry.cx = packed.cx; entry.cy = packed.cy; entry.cz = packed.cz;
          entry.ex = packed.ex; entry.ey = packed.ey; entry.ez = packed.ez;
        }
        if (ni && entry.iHash !== iHash) {
          if (entry.geom.refCount > 1 || entry.geom.geomKey) {
            const packed = packMesh36(r, bytes, start, n);
            deleteMeshResources({ geom: entry.geom });
            const priv = createPrivateGeom(r, packed, bytes, ib, ni, ilen, vertexColor);
            entry.geom = priv; entry.id = priv.id;
            entry.vbo = priv.vbo; entry.ibo = priv.ibo;
            entry.depthVao = priv.depthVao; entry.colorVao = priv.colorVao;
          } else {
            gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, entry.geom.ibo);
            gl.bufferSubData(gl.ELEMENT_ARRAY_BUFFER, 0, bytes.subarray(ib, ib + ilen));
            entry.geom.iHash = iHash;
          }
          entry.iHash = iHash;
        }
        entry.lastFrame = r.frameId;
      }
      mesh = entry.geom;
      vbo = mesh.vbo;
      ibo = mesh.ibo;
      if (!translucent) {
        let prevList = r.frameDraws.get(mesh.id);
        if (prevList) {
          for (let j = 0; j < prevList.length; j++) {
            const pc = prevList[j];
            if (pc.rawColor === color && pc.lit === lit && pc.effect === effect &&
                pc.vertexColor === vertexColor && eqMat4(pc.model, r.model) && eqMat4(pc.vp, r.vp)) {
              return true;
            }
          }
        }
      }
    } else {
      // Pack 64-byte vertices to 36 bytes for both stream cache and streaming VBO.
      const packed = packMesh36(r, bytes, start, n);
      // Effects (mode 1/2) never cast shadows (skipped in depth pass), so
      // frustum-cull them here before caching or uploading to the stream VBO.
      if (effect) {
        mulMat4(r.mvp, r.vp, r.model);
        if (!aabbInFrustum(r.mvp, packed.cx, packed.cy, packed.cz, packed.ex, packed.ey, packed.ez, true)) {
          return true;
        }
      }
      if (!ni && length >= 2048) {
        const sKey = packed.h1 + ":" + packed.h2 + ":" + n;
        r.streamSeenCur.add(sKey);
        const bucket = r.streamCache.get(sKey);
        if (bucket) {
          const arr = Array.isArray(bucket) ? bucket : [bucket];
          for (let i = 0; i < arr.length; i++) {
            const se = arr[i];
            if (eqBytes(se.packedBytes, packed.data)) {
              se.lastFrame = r.frameId;
              mesh = se;
              vbo = se.vbo;
              break;
            }
          }
        }
        if (!mesh && r.streamSeenPrev.has(sKey) && r.streamCache.size < 256) {
          const svbo = gl.createBuffer();
          gl.bindBuffer(gl.ARRAY_BUFFER, svbo);
          gl.bufferData(gl.ARRAY_BUFFER, packed.data, gl.STATIC_DRAW);
          const { depthVao, colorVao } = createMeshVaos(svbo, null, vertexColor);
          const se = {
            id: ++r.nextMeshId, vbo: svbo, ibo: null, depthVao, colorVao, vcEnabled: vertexColor,
            instDepthVao: null, instColorVao: null, instVcEnabled: false,
            vHash: packed.h1, iHash: 0,
            cx: packed.cx, cy: packed.cy, cz: packed.cz, ex: packed.ex, ey: packed.ey, ez: packed.ez,
            packedBytes: packed.data.slice(), lastFrame: r.frameId,
            lastShadowVHash: packed.h1, dynamicUntilFrame: 0,
          };
          if (!bucket) r.streamCache.set(sKey, se);
          else if (Array.isArray(bucket)) bucket.push(se);
          else r.streamCache.set(sKey, [bucket, se]);
          mesh = se;
          vbo = svbo;
        }
      }
      if (!mesh) {
        vertexOffset = r.vertexBytes;
        indexOffset = r.indexBytes;
        const packedBytes = packed.data.length;
        if (r.vertices.length < vertexOffset + packedBytes) {
          const data = new Uint8Array(Math.max(4096, vertexOffset + packedBytes, r.vertices.length * 2));
          data.set(r.vertices);
          r.vertices = data;
        }
        r.vertices.set(packed.data, vertexOffset);
        r.vertexBytes += packedBytes;
        if (ni) {
          appendSpan(r, "elements", r.indexBytes, bytes, ib, ilen);
          r.indexBytes += Math.ceil(ilen / 4) * 4;
        }
      }
    }
    const cmd = command(r);
    cmd.cube = false; cmd.mesh = mesh; cmd.rawColor = color;
    cmd.x = 0; cmd.y = 0; cmd.z = 0; cmd.scale = 1;
    cmd.count = ni || n;
    cmd.cr = cr; cmd.cg = cg; cmd.cb = cb; cmd.ca = ca;
    cmd.wide = wide; cmd.indexed = ni > 0;
    cmd.vbo = vbo; cmd.ibo = ibo;
    cmd.vertexOffset = vertexOffset; cmd.indexOffset = indexOffset;
    cmd.translucent = translucent; cmd.effect = effect; cmd.lit = lit; cmd.vertexColor = vertexColor;
    cmd.sortKey = (((lit ? 4 : 0) | (effect ? 2 : 0) | (vertexColor ? 1 : 0)) << 20) + (mesh ? mesh.id : 0);
    if (mesh && !translucent) {
      let prevList = r.frameDraws.get(mesh.id);
      if (!prevList) {
        prevList = r.frameDrawPool[r.frameDrawPoolUsed++];
        if (!prevList) { prevList = []; r.frameDrawPool.push(prevList); }
        prevList.length = 0;
        r.frameDraws.set(mesh.id, prevList);
      }
      prevList.push(cmd);
    }
    r.receivers ||= cmd.lit;
    return true;
  }

  function hashMat4(h, m) {
    const f = m;
    for (let k = 0; k < 16; k++) {
      h = Math.imul(h ^ Math.round(f[k] * 1024), 0x01000193);
    }
    return h;
  }

  function classifyShadowCasters(r) {
    // Accumulate a per-mesh instance-set hash across ALL instances submitted
    // this frame so static instanced meshes keep hitting the static shadow cache.
    const seen = r._shadowMeshes || (r._shadowMeshes = []);
    seen.length = 0;
    for (let i = 0; i < r.count; i++) {
      const c = r.commands[i];
      if (c.translucent || c.effect) { c.dynShadow = false; continue; }
      const m = c.mesh;
      if (!m) { c.dynShadow = true; continue; }
      if (m.shadowFrameSeen !== r.frameId) {
        m.shadowFrameSeen = r.frameId;
        m.curInstHash = 0;
        m.curInstCount = 0;
        seen.push(m);
      }
      // Commutative XOR + additive mix so instance order doesn't churn hash.
      const mh = hashMat4(0x811c9dc5 | 0, c.model) | 0;
      m.curInstHash = (m.curInstHash + mh) | 0;
      m.curInstCount++;
    }
    for (let i = 0; i < seen.length; i++) {
      const m = seen[i];
      if (m.prevInstCount === undefined) {
        m.prevInstHash = m.curInstHash;
        m.prevInstCount = m.curInstCount;
        m.lastShadowVHash = m.vHash;
      } else if (m.prevInstHash !== m.curInstHash || m.prevInstCount !== m.curInstCount || m.lastShadowVHash !== m.vHash) {
        m.dynamicUntilFrame = r.frameId + 120;
        m.prevInstHash = m.curInstHash;
        m.prevInstCount = m.curInstCount;
        m.lastShadowVHash = m.vHash;
      }
    }
    let dynCount = 0;
    for (let i = 0; i < r.count; i++) {
      const c = r.commands[i];
      if (c.translucent || c.effect) continue;
      const m = c.mesh;
      if (!m) { dynCount++; continue; }
      const isDyn = r.frameId <= m.dynamicUntilFrame;
      c.dynShadow = isDyn;
      if (isDyn) dynCount++;
    }
    return { dynCount };
  }

  function computeShadowHash(r, target) {
    let h = (0x811c9dc5 ^ target.size) | 0;
    h = hashMat4(h, target.matrix);
    for (let i = 0; i < r.count; i++) {
      const c = r.commands[i];
      if (c.translucent || c.effect || c.dynShadow) continue;
      if (c.mesh) {
        h = Math.imul(h ^ c.mesh.id, 0x01000193);
        h = Math.imul(h ^ c.mesh.vHash, 0x01000193);
        h = Math.imul(h ^ c.mesh.iHash, 0x01000193);
        h = hashMat4(h, c.model);
      }
    }
    return h >>> 0;
  }

  function buildDrawOrder(r, depth) {
    const opaque = r.opaqueOrder;
    const alpha = r.alphaOrder;
    const cmds = r.commands;
    opaque.length = 0;
    alpha.length = 0;
    for (let i = 0; i < r.count; i++) {
      const c = cmds[i];
      if (c.translucent) {
        if (!depth) alpha.push(i);
      } else {
        opaque.push(i);
      }
    }
    // Insertion sort on precomputed integer sortKey (nearly sorted per frame).
    for (let i = 1; i < opaque.length; i++) {
      const idx = opaque[i];
      const key = cmds[idx].sortKey;
      let j = i - 1;
      while (j >= 0 && cmds[opaque[j]].sortKey > key) {
        opaque[j + 1] = opaque[j];
        j--;
      }
      opaque[j + 1] = idx;
    }
  }

  function ensureInstCapacity(r, floatCount, batchCount) {
    if (r.instF32.length < floatCount) {
      r.instF32 = new Float32Array(Math.max(floatCount, r.instF32.length * 2));
    }
    if (r.batchIdx.length < batchCount) {
      r.batchIdx = new Int32Array(Math.max(batchCount, r.batchIdx.length * 2));
    }
  }

  function setupColorUniforms(u, r, target) {
    if (u.shadowPass) gl.uniform1i(u.shadowPass, 0);
    if (u.eye) gl.uniform3fv(u.eye, r.cameraPosition);
    if (u.sun) gl.uniform4fv(u.sun, r.sunlight);
    if (u.liquid) gl.uniform4fv(u.liquid, r.liquid);
    if (u.sunMap) gl.uniform1i(u.sunMap, 1);
    if (u.sunFilter) gl.uniform2f(u.sunFilter, target ? target.size : 0, r.diameter);
    if (u.fastShadow) gl.uniform1i(u.fastShadow, r.isSoftware ? 1 : 0);
    if (target && u.sunProjection) {
      gl.activeTexture(gl.TEXTURE1);
      gl.bindTexture(gl.TEXTURE_2D, target.activeMap || target.map);
      gl.uniformMatrix4fv(u.sunProjection, false, target.matrix);
      gl.activeTexture(gl.TEXTURE0);
    }
  }

  function drawPass(r,target,depth,shadowMode=0) {
    let curU = depth ? r.depth : r.color;
    let lastProg = null;
    let litGlobalsSet = false;
    let instGlobalsSet = false;
    let lastVao = null;
    let lastVbo = null;
    let lastIbo = null;
    let lastVertexOffset = -1;
    let lastVertexColor = null;
    let lastLit = null;
    let lastEffect = null;
    let lastOriginX = NaN, lastOriginY = NaN, lastOriginZ = NaN, lastScale = NaN;
    let lastVpValid = false;
    let lastColorValid = false;
    let lastCR = 0, lastCG = 0, lastCB = 0, lastCA = 0;
    let vcConstWhite = false;
    const mvp = r.mvp;
    const opaque = r.opaqueOrder;
    const alpha = r.alphaOrder;
    const total = depth ? opaque.length : opaque.length + alpha.length;

    const useProgramTracked = (u) => {
      if (u.program !== lastProg) {
        gl.useProgram(u.program);
        if (_perf && _perf.cur) _perf.cur.programSwitches++;
        lastProg = u.program;
        curU = u;
        lastLit = null; lastEffect = null;
        lastOriginX = NaN; lastOriginY = NaN; lastOriginZ = NaN; lastScale = NaN;
        lastVpValid = false; lastColorValid = false;
        if (!depth && u === r.color && !litGlobalsSet) {
          setupColorUniforms(u, r, target);
          litGlobalsSet = true;
        } else if (!depth && u === r.colorInst && !instGlobalsSet) {
          setupColorUniforms(u, r, target);
          instGlobalsSet = true;
        } else if (depth && u.shadowPass) {
          gl.uniform1i(u.shadowPass, 1);
        }
      }
    };

    if (!depth) {
      gl.vertexAttrib4f(1, 1, 1, 1, 1);
      vcConstWhite = true;
    }

    let blendActive = false;
    let sawTranslucent = false;
    let oi = 0;
    while (oi < total) {
      const isOpaque = oi < opaque.length;
      if (!isOpaque && !blendActive) {
        gl.enable(gl.BLEND);
        gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
        gl.depthMask(false);
        blendActive = true;
        sawTranslucent = true;
      }
      const list = isOpaque ? opaque : alpha;
      const listIdx = isOpaque ? oi : oi - opaque.length;
      const idx0 = list[listIdx];
      const c = r.commands[idx0];
      if (depth) {
        if (c.translucent || c.effect || (shadowMode === 1 && c.dynShadow) || (shadowMode === 2 && !c.dynShadow)) {
          oi++;
          continue;
        }
      }
      const mesh = c.mesh;
      // Hardware instancing batch for consecutive commands sharing the same mesh and state.
      if (mesh) {
        const keyLit = c.lit, keyEff = c.effect, keyVc = c.vertexColor;
        const maxScan = isOpaque ? opaque.length : alpha.length;
        let runEnd = listIdx + 1;
        while (runEnd < maxScan) {
          const nc = r.commands[list[runEnd]];
          if (!nc.mesh || nc.mesh.id !== mesh.id) break;
          if (!depth && (nc.lit !== keyLit || nc.effect !== keyEff || nc.vertexColor !== keyVc || !eqMat4(nc.vp, c.vp))) break;
          runEnd++;
        }
        const runLen = runEnd - listIdx;
        if (runLen >= 2) {
          ensureInstCapacity(r, runLen * (depth ? 16 : 20), runLen);
          let vis = 0;
          const bIdx = r.batchIdx;
          const instF = r.instF32;
          for (let j = listIdx; j < runEnd; j++) {
            const cj = r.commands[list[j]];
            if (depth && ((shadowMode === 1 && cj.dynShadow) || (shadowMode === 2 && !cj.dynShadow))) continue;
            mulMat4(mvp, depth ? target.matrix : cj.vp, cj.model);
            if (!aabbInFrustum(mvp, mesh.cx, mesh.cy, mesh.cz, mesh.ex, mesh.ey, mesh.ez, !depth)) continue;
            if (depth) {
              instF.set(mvp, vis * 16);
            } else {
              const base = vis * 20;
              instF.set(cj.model, base);
              instF[base + 16] = cj.cr;
              instF[base + 17] = cj.cg;
              instF[base + 18] = cj.cb;
              instF[base + 19] = cj.ca;
            }
            bIdx[vis++] = list[j];
          }
          if (vis >= 2) {
            const targetU = depth ? r.depthInst : ((keyLit || keyEff) ? r.colorInst : r.unlitInst);
            useProgramTracked(targetU);
            const vao = depth ? ensureMeshInstDepthVao(r, mesh) : ensureMeshInstColorVao(r, mesh, keyVc);
            if (vao !== lastVao) {
              gl.bindVertexArray(vao);
              if (_perf && _perf.cur) _perf.cur.vaoBinds++;
              lastVao = vao; lastVbo = null; lastIbo = null; lastVertexOffset = -1; lastVertexColor = null;
            }
            if (!depth) {
              if (keyVc !== mesh.instVcEnabled) {
                if (keyVc) gl.enableVertexAttribArray(1);
                else gl.disableVertexAttribArray(1);
                mesh.instVcEnabled = keyVc;
              }
              if (!keyVc && !vcConstWhite) { gl.vertexAttrib4f(1,1,1,1,1); vcConstWhite = true; }
              if (curU.viewProjection && (!lastVpValid || !eqMat4(r.lastVp, c.vp))) {
                gl.uniformMatrix4fv(curU.viewProjection, false, c.vp);
                r.lastVp.set(c.vp);
                lastVpValid = true;
              }
              if (curU.effect) {
                const effVal = keyEff ? 1 : 0;
                if (effVal !== lastEffect) { gl.uniform1i(curU.effect, effVal); lastEffect = effVal; }
              }
              if (curU.lit) {
                const litVal = keyLit ? 1 : 0;
                if (litVal !== lastLit) { gl.uniform1i(curU.lit, litVal); lastLit = litVal; }
              }
            }
            if (lastOriginX !== 0 || lastOriginY !== 0 || lastOriginZ !== 0) {
              gl.uniform3f(curU.origin, 0, 0, 0);
              lastOriginX = lastOriginY = lastOriginZ = 0;
            }
            if (lastScale !== 1) { gl.uniform1f(curU.scale, 1); lastScale = 1; }
            const floatsUsed = vis * (depth ? 16 : 20);
            const uploadBytes = floatsUsed * 4;
            gl.bindBuffer(gl.ARRAY_BUFFER, r.instanceBuf);
            if (uploadBytes > r.instanceBufCap) {
              const newCap = Math.max(4096, uploadBytes * 2);
              gl.bufferData(gl.ARRAY_BUFFER, newCap, gl.STREAM_DRAW);
              r.instanceBufCap = newCap;
            }
            gl.bufferSubData(gl.ARRAY_BUFFER, 0, instF, 0, floatsUsed);
            if (_perf && _perf.cur) {
              _perf.cur.bufferUploads++;
              _perf.cur.bufferUploadBytes += uploadBytes;
              _perf.cur.draws++;
              _perf.cur.instancedDraws++;
              _perf.cur.triangles += ((c.count / 3) | 0) * vis;
            }
            if (c.indexed) gl.drawElementsInstanced(gl.TRIANGLES, c.count, c.wide ? gl.UNSIGNED_INT : gl.UNSIGNED_SHORT, c.indexOffset, vis);
            else gl.drawArraysInstanced(gl.TRIANGLES, 0, c.count, vis);
            oi += runLen;
            continue;
          } else if (vis === 0) {
            oi += runLen;
            continue;
          }
          // vis === 1: fall through to draw the single visible instance via non-instanced path
          const soleCmd = r.commands[bIdx[0]];
          oi += runLen;
          drawSingleCmd(soleCmd);
          continue;
        }
      }
      oi++;
      drawSingleCmd(c);
    }
    if (blendActive) {
      gl.depthMask(true);
      gl.disable(gl.BLEND);
    }
    if (sawTranslucent) setDataset("webgl3dAlpha", "1");
    gl.bindVertexArray(null);

    function drawSingleCmd(c) {
      const mesh = c.mesh;
      if (mesh) {
        mulMat4(mvp, depth ? target.matrix : c.vp, c.model);
        if (!aabbInFrustum(mvp, mesh.cx, mesh.cy, mesh.cz, mesh.ex, mesh.ey, mesh.ez, !depth)) return;
      }
      const targetU = depth ? r.depth : ((c.lit || c.effect) ? r.color : r.unlit);
      useProgramTracked(targetU);
      if (mesh) {
        const vao = depth ? mesh.depthVao : mesh.colorVao;
        if (vao !== lastVao) {
          gl.bindVertexArray(vao);
          if (_perf && _perf.cur) _perf.cur.vaoBinds++;
          lastVao = vao; lastVbo = null; lastIbo = null; lastVertexOffset = -1; lastVertexColor = null;
        }
        if (!depth) {
          if (c.vertexColor !== mesh.vcEnabled) {
            if (c.vertexColor) gl.enableVertexAttribArray(1);
            else gl.disableVertexAttribArray(1);
            mesh.vcEnabled = c.vertexColor;
          }
          if (!c.vertexColor && !vcConstWhite) {
            gl.vertexAttrib4f(1,1,1,1,1);
            vcConstWhite = true;
          }
        }
      } else {
        const vao = c.cube ? r.cube : r.triangles;
        if (vao !== lastVao) {
          gl.bindVertexArray(vao);
          if (_perf && _perf.cur) _perf.cur.vaoBinds++;
          lastVao = vao; lastVbo = null; lastIbo = null; lastVertexOffset = -1;
          if (vao === r.triangles) {
            if (depth) {
              gl.disableVertexAttribArray(1);
              gl.disableVertexAttribArray(2);
              gl.disableVertexAttribArray(3);
            } else {
              gl.enableVertexAttribArray(2);
              gl.enableVertexAttribArray(3);
            }
            lastVertexColor = null;
          }
        }
        if (!c.cube) {
          const vbo = c.vbo || r.stream;
          const off = c.vertexOffset;
          if (vbo !== lastVbo) {
            gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
            lastVbo = vbo; lastVertexOffset = -1;
          }
          if (off !== lastVertexOffset) {
            gl.vertexAttribPointer(0,3,gl.FLOAT,false,36,off);
            if (!depth) {
              gl.vertexAttribPointer(1,4,gl.UNSIGNED_BYTE,true,36,off+20);
              gl.vertexAttribPointer(2,2,gl.FLOAT,false,36,off+12);
              gl.vertexAttribPointer(3,3,gl.FLOAT,false,36,off+24);
            }
            lastVertexOffset = off;
          }
          if (!depth && c.vertexColor !== lastVertexColor) {
            if (c.vertexColor) gl.enableVertexAttribArray(1);
            else {
              gl.disableVertexAttribArray(1);
              if (!vcConstWhite) { gl.vertexAttrib4f(1,1,1,1,1); vcConstWhite = true; }
            }
            lastVertexColor = c.vertexColor;
          }
          if (c.indexed) {
            const ibo = c.ibo || r.indices;
            if (ibo !== lastIbo) {
              gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, ibo);
              lastIbo = ibo;
            }
          }
        }
        if (depth) mulMat4(mvp, target.matrix, c.model);
      }
      if (c.x !== lastOriginX || c.y !== lastOriginY || c.z !== lastOriginZ) {
        gl.uniform3f(curU.origin,c.x,c.y,c.z);
        lastOriginX = c.x; lastOriginY = c.y; lastOriginZ = c.z;
      }
      if (c.scale !== lastScale) {
        gl.uniform1f(curU.scale,c.scale);
        lastScale = c.scale;
      }
      if (depth) {
        gl.uniformMatrix4fv(curU.mvp,false,mvp);
      } else {
        if (!lastVpValid || !eqMat4(r.lastVp, c.vp)) {
          gl.uniformMatrix4fv(curU.viewProjection,false,c.vp);
          r.lastVp.set(c.vp);
          lastVpValid = true;
        }
        gl.uniformMatrix4fv(curU.model,false,c.model);
        if (!lastColorValid || c.cr !== lastCR || c.cg !== lastCG || c.cb !== lastCB || c.ca !== lastCA) {
          gl.uniform4f(curU.baseColor, c.cr, c.cg, c.cb, c.ca);
          lastCR = c.cr; lastCG = c.cg; lastCB = c.cb; lastCA = c.ca;
          lastColorValid = true;
        }
        if (curU.effect) {
          const effVal = c.effect ? 1 : 0;
          if (effVal !== lastEffect) { gl.uniform1i(curU.effect,effVal); lastEffect = effVal; }
        }
        if (curU.lit) {
          const litVal = c.lit ? 1 : 0;
          if (litVal !== lastLit) { gl.uniform1i(curU.lit,litVal); lastLit = litVal; }
        }
      }
      if (_perf && _perf.cur) {
        _perf.cur.draws++;
        _perf.cur.triangles += (c.count / 3) | 0;
        _perf.cur.uniformCalls += 2;
      }
      if (c.indexed) gl.drawElements(gl.TRIANGLES,c.count,c.wide?gl.UNSIGNED_INT:gl.UNSIGNED_SHORT,c.indexOffset);
      else gl.drawArrays(gl.TRIANGLES,0,c.count);
    }
  }

  function endWebgl3d(memoryRef) {
    const r = webgl3d;
    if (!r?.active) return;
    if (memoryRef) {
      flushPendingWebMeshes(memoryRef);
      if (memoryRef._drawStatePtr) {
        ny.u8(memoryRef);
        memoryRef._u32[memoryRef._drawStatePtr >>> 2] = 0;
      }
    }
    r.active = false;
    if (!r.count || gl.isContextLost()) return;
    if (r.vertexBytes) {
      gl.bindVertexArray(r.triangles);
      gl.bindBuffer(gl.ARRAY_BUFFER,r.stream);
      gl.bufferData(gl.ARRAY_BUFFER,r.vertices,gl.STREAM_DRAW,0,r.vertexBytes);
      if (_perf && _perf.cur) { _perf.cur.bufferUploads++; _perf.cur.bufferUploadBytes += r.vertexBytes; }
      gl.enableVertexAttribArray(0);
      gl.enableVertexAttribArray(2);
      gl.enableVertexAttribArray(3);
      gl.vertexAttribPointer(2,2,gl.FLOAT,false,36,12);
      gl.vertexAttribPointer(3,3,gl.FLOAT,false,36,24);
      if (r.indexBytes) {
        gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER,r.indices);
        gl.bufferData(gl.ELEMENT_ARRAY_BUFFER,r.elements,gl.STREAM_DRAW,0,r.indexBytes);
        if (_perf && _perf.cur) { _perf.cur.bufferUploads++; _perf.cur.bufferUploadBytes += r.indexBytes; }
      }
      gl.bindVertexArray(null);
    }
    if (_perf && _perf.cur) { _perf.cur.commands = r.count; _perf.cur.frameId = r.frameId; }
    buildDrawOrder(r, false);
    const _shT0 = _perf ? performance.now() : 0;
    const target = r.receivers && r.sunlight[3]>0 && r.diameter>=0 && sunTarget(r);
    if (target) {
      projectSun(r,target);
      const { dynCount } = classifyShadowCasters(r);
      const staticHash = computeShadowHash(r, target);
      const refresh = staticHash !== r.lastShadowHash || r.lastShadowSize !== target.size;
      if (_perf && _perf.cur) {
        _perf.cur.dynShadowCasters = dynCount;
        _perf.cur.staticShadowHit = refresh ? 0 : 1;
      }
      // With an actively moving sun/camera and dynamic casters, render the whole
      // map once. Once the static hash stabilizes, bake staticFbo so subsequent
      // frames blit + draw only dynamic casters instead of re-walking the scene.
      const staticMoving = staticHash !== r.prevCandidateHash;
      r.prevCandidateHash = staticHash;
      if (refresh && dynCount && staticMoving) {
        gl.bindFramebuffer(gl.FRAMEBUFFER, target.fbo);
        gl.viewport(0,0,target.size,target.size);
        gl.clear(gl.DEPTH_BUFFER_BIT);
        gl.enable(gl.POLYGON_OFFSET_FILL);
        gl.polygonOffset(0.35,1.0);
        drawPass(r,target,true,0);
        gl.disable(gl.POLYGON_OFFSET_FILL);
        target.activeMap = target.map;
      } else {
        if (refresh) {
          gl.bindFramebuffer(gl.FRAMEBUFFER,target.staticFbo);
          gl.viewport(0,0,target.size,target.size);
          gl.clear(gl.DEPTH_BUFFER_BIT);
          gl.enable(gl.POLYGON_OFFSET_FILL);
          gl.polygonOffset(0.35,1.0);
          drawPass(r,target,true,1);
          gl.disable(gl.POLYGON_OFFSET_FILL);
          r.lastShadowHash = staticHash;
          r.lastShadowSize = target.size;
        }
        if (dynCount === 0) {
          target.activeMap = target.staticMap;
        } else {
          gl.bindFramebuffer(gl.READ_FRAMEBUFFER, target.staticFbo);
          gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, target.fbo);
          gl.blitFramebuffer(0, 0, target.size, target.size, 0, 0, target.size, target.size,
            gl.DEPTH_BUFFER_BIT, gl.NEAREST);
          gl.bindFramebuffer(gl.READ_FRAMEBUFFER, null);
          gl.bindFramebuffer(gl.FRAMEBUFFER, target.fbo);
          gl.viewport(0,0,target.size,target.size);
          gl.enable(gl.POLYGON_OFFSET_FILL);
          gl.polygonOffset(0.35,1.0);
          drawPass(r,target,true,2);
          gl.disable(gl.POLYGON_OFFSET_FILL);
          target.activeMap = target.map;
        }
      }
      gl.bindFramebuffer(gl.FRAMEBUFFER,null);
      gl.viewport(0,0,canvas.width,canvas.height);
    }
    if (_perf && _perf.cur) _perf.cur.shadowPassMs += performance.now() - _shT0;
    const _dpT0 = _perf ? performance.now() : 0;
    if (r.sky && r.receivers) {
      gl.useProgram(r.sky.program);
      gl.uniformMatrix4fv(r.sky.viewProjection, false, r.vp);
      gl.uniform4fv(r.sky.sun, r.sunlight);
      gl.bindVertexArray(null);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
      if (_perf && _perf.cur) { _perf.cur.draws++; _perf.cur.triangles++; _perf.cur.programSwitches++; }
    }
    drawPass(r,target,false,0);
    if (_perf && _perf.cur) _perf.cur.drawPassMs += performance.now() - _dpT0;
    if (r.streamCache.size > 0 && (r.frameId & 15) === 0) {
      for (const [k, bucket] of r.streamCache) {
        if (Array.isArray(bucket)) {
          let w = 0;
          for (let i = 0; i < bucket.length; i++) {
            const e = bucket[i];
            if (r.frameId - e.lastFrame > 16) deleteMeshResources(e);
            else bucket[w++] = e;
          }
          bucket.length = w;
          if (w === 0) r.streamCache.delete(k);
          else if (w === 1) r.streamCache.set(k, bucket[0]);
        } else if (r.frameId - bucket.lastFrame > 16) {
          deleteMeshResources(bucket);
          r.streamCache.delete(k);
        }
      }
    }
    if (r.meshCache.size > 4096 && (r.frameId % 120) === 0) {
      let evicted = false;
      for (const [k, bucket] of r.meshCache) {
        if (Array.isArray(bucket)) {
          let w = 0;
          for (let i = 0; i < bucket.length; i++) {
            const e = bucket[i];
            if (r.frameId - e.lastFrame > 120) { deleteMeshResources(e); evicted = true; }
            else bucket[w++] = e;
          }
          bucket.length = w;
          if (w === 0) r.meshCache.delete(k);
          else if (w === 1) r.meshCache.set(k, bucket[0]);
        } else if (r.frameId - bucket.lastFrame > 120) {
          deleteMeshResources(bucket);
          r.meshCache.delete(k);
          evicted = true;
        }
      }
      if (evicted) r.lastShadowHash = null;
    }
    setDataset("framePixels", "1");
    setDataset("webgl3d", "1");
  }

  function presentPixels(memoryRef, pixels, width, height) {
    const start = ny.ptr(pixels), w = Number(width), h = Number(height);
    const bytes = ny.u8(memoryRef);
    if (start <= 0 || w < 1 || h < 1 || w * h * 4 > bytes.length - start)
      throw new RangeError("Invalid RGBA framebuffer");
    const s = memoryRef.surface;
    if (s && s.pendingSolidFill && start === s.start && w === s.w && h === s.h) {
      new Uint32Array(bytes.buffer, start, w * h).fill(s.solidFillU32);
      s.pendingSolidFill = false;
    }
    const rgba = bytes.subarray(start, start + w * h * 4);
    framePresented = true;
    setDataset("framePixels", "1");
    if (gl && !gl.isContextLost()) {
      present(rgba, w, h, false, s && start === s.start && w === s.w && h === s.h ? s : null);
    } else {
      const image = new ImageData(new Uint8ClampedArray(rgba.buffer, start, rgba.length), w, h);
      setStageSize(w, h);
      ctx.putImageData(image, 0, 0);
      present();
    }
  }

  function present(pixels = null, w = stage.width, h = stage.height, background = false, surf = null) {
    setStageMode("web");
    if (!ctx) return;
    if (!gl || gl.isContextLost()) {
      canvas.style.backgroundImage = `url("${stage.toDataURL("image/png")}")`;
      canvas.style.backgroundSize = "100% 100%";
      canvas.style.backgroundRepeat = "no-repeat";
      return;
    }
    if (webgl3d?.active) endWebgl3d();
    gl.disable(gl.DEPTH_TEST);
    const overlay3d = webgl3d && webgl3d.drawn;
    if (overlay3d) webgl3d.drawn = false;
    if (overlay3d && !background && surf && surf.cleanAfter3d) {
      presentCount++;
      setDataset("presented", String(presentCount));
      return;
    }
    canvas.style.backgroundImage = "none";
    const _prT0 = _perf ? performance.now() : 0;
    try {
      gl.useProgram(program);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, tex);
      gl.bindVertexArray(screenQuad);
      if (_perf && _perf.cur) { _perf.cur.programSwitches++; _perf.cur.textureBinds++; _perf.cur.vaoBinds++; }
      // A Wasm view is valid until the next memory.grow. Upload synchronously
      // and reuse texture storage across frames of the same size.
      let useScissor = false;
      let scissorBands = null;
      if (pixels) {
        if (w !== uploadWidth || h !== uploadHeight) {
          gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
          if (_perf && _perf.cur) { _perf.cur.texUploads++; _perf.cur.texUploadBytes += pixels.byteLength; }
        } else if (surf && surf.dirtyBands && surf.dirtyY1 > surf.dirtyY0) {
          const bands = surf.dirtyBands;
          const nb = bands.length;
          let b = 0;
          if (overlay3d) {
            if (!surf.prevDirtyBands) surf.prevDirtyBands = new Uint8Array(nb);
            surf.prevDirtyBands.set(bands);
            scissorBands = [];
          }
          while (b < nb) {
            if (!bands[b]) { b++; continue; }
            const b0 = b;
            while (b < nb && bands[b]) b++;
            const r0 = b0 * 32, r1 = Math.min(h, b * 32);
            if (r1 > r0) {
              gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, r0, w, r1 - r0, gl.RGBA, gl.UNSIGNED_BYTE,
                pixels.subarray(r0 * w * 4, r1 * w * 4));
              if (_perf && _perf.cur) { _perf.cur.texUploads++; _perf.cur.texUploadBytes += (r1 - r0) * w * 4; }
              if (scissorBands) scissorBands.push(r0, r1);
            }
          }
          surf.prevDirtyY0 = Math.max(0, surf.dirtyY0);
          surf.prevDirtyY1 = Math.min(h, surf.dirtyY1);
          if (scissorBands && scissorBands.length > 0) useScissor = true;
        } else if (overlay3d && surf && surf.dirtyY1 > surf.dirtyY0) {
          const r0 = Math.max(0, surf.dirtyY0), r1 = Math.min(h, surf.dirtyY1);
          if (r1 > r0) {
            gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, r0, w, r1 - r0, gl.RGBA, gl.UNSIGNED_BYTE,
              pixels.subarray(r0 * w * 4, r1 * w * 4));
            if (_perf && _perf.cur) { _perf.cur.texUploads++; _perf.cur.texUploadBytes += (r1 - r0) * w * 4; }
            surf.prevDirtyY0 = r0;
            surf.prevDirtyY1 = r1;
            const sy = Math.max(0, Math.floor((h - r1) * canvas.height / h));
            const sy1 = Math.min(canvas.height, Math.ceil((h - r0) * canvas.height / h));
            if (sy1 > sy) {
              gl.enable(gl.SCISSOR_TEST);
              gl.scissor(0, sy, canvas.width, sy1 - sy);
              useScissor = true;
            }
          }
        } else {
          gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
          if (_perf && _perf.cur) { _perf.cur.texUploads++; _perf.cur.texUploadBytes += pixels.byteLength; }
        }
      } else {
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, stage);
        if (_perf && _perf.cur) { _perf.cur.texUploads++; _perf.cur.texUploadBytes += stage.width * stage.height * 4; }
      }
      uploadWidth = w;
      uploadHeight = h;
      if (overlay3d) {
        gl.disable(gl.DEPTH_TEST);
        gl.enable(gl.BLEND);
        gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
      } else {
        const cc = background && webgl3d?.clearColor ? webgl3d.clearColor : null;
        if (cc) {
          gl.clearColor(cc[0], cc[1], cc[2], cc[3]);
          gl.clear(gl.COLOR_BUFFER_BIT);
          gl.enable(gl.BLEND);
          gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
        } else {
          gl.disable(gl.BLEND);
          gl.clearColor(0, 0, 0, 1);
          gl.clear(gl.COLOR_BUFFER_BIT);
        }
      }
      if (scissorBands && scissorBands.length > 0) {
        gl.enable(gl.SCISSOR_TEST);
        for (let k = 0; k < scissorBands.length; k += 2) {
          const r0 = scissorBands[k], r1 = scissorBands[k + 1];
          const sy = Math.max(0, Math.floor((h - r1) * canvas.height / h));
          const sy1 = Math.min(canvas.height, Math.ceil((h - r0) * canvas.height / h));
          if (sy1 > sy) {
            gl.scissor(0, sy, canvas.width, sy1 - sy);
            gl.drawArrays(gl.TRIANGLES, 0, 6);
          }
        }
        gl.disable(gl.SCISSOR_TEST);
      } else {
        gl.drawArrays(gl.TRIANGLES, 0, 6);
        if (useScissor) gl.disable(gl.SCISSOR_TEST);
      }
      if (overlay3d || (background && webgl3d?.clearColor)) gl.disable(gl.BLEND);
      if (background) return;
      presentCount++;
      setDataset("presented", String(presentCount));
      if (_perf && !_perf.startup.firstPresentMs) _perf.startup.firstPresentMs = performance.now() - _perf.t0;
    } finally {
      gl.bindVertexArray(null);
      if (_perf && _perf.cur) _perf.cur.presentMs += performance.now() - _prT0;
    }
  }

  // Mirror of rt_runtime_tag_raw_name (src/code/backend/runtime/shared.h) — maps Ny type name strings to
  // their integer tag values used by the runtime. Must stay in sync with shared.h constants.
  function nyRuntimeTagRaw(name) {
    switch (name) {
      case "nil":      return 0;
      case "int":      return 1;
      case "ffi_ptr":  return 6;
      case "list":     return 100;
      case "dict":     return 101;
      case "dict_tbl": return 108;
      case "set":      return 102;
      case "tuple":    return 103;
      case "ok":       return 104;
      case "err":      return 105;
      case "range":    return 106;
      case "closure":  return 107;
      case "ptr":      return 107; // TAG_CLOSURE matches ptr per shared.h
      case "float":    return 110;
      case "complex":  return 111;
      case "str":      return 120;
      case "str_const":return 121;
      case "bytes":    return 122;
      case "bigint":   return 130;
      case "bigfloat": return 131;
      case "kwarg":    return 150;
      default:         return 0;
    }
  }

  const SCRATCH = new DataView(new ArrayBuffer(8));
  const nyExit = (code) => Object.assign(new Error(`exit(${code})`), { nyExit: true, code });
  const ny = {

    ptr(v) { return typeof v === "bigint" ? Number(v) : Number(v || 0); },
    markObject(memoryRef, p) {
      if (memoryRef) {
        const idx = Number(p);
        if (idx >= 0 && (idx & 7) === 0) {
          const bit = idx >>> 3;
          const byteIdx = bit >>> 3;
          let bits = memoryRef._objBits;
          if (!bits) {
            bits = new Uint8Array(Math.max(1 << 20, (byteIdx + 1) << 1));
            memoryRef._objBits = bits;
          } else if (byteIdx >= bits.length) {
            const grown = new Uint8Array(Math.max(bits.length << 1, (byteIdx + 1) << 1));
            grown.set(bits);
            bits = grown;
            memoryRef._objBits = bits;
          }
          bits[byteIdx] |= 1 << (bit & 7);
        } else {
          if (!memoryRef._objFallback) memoryRef._objFallback = new Set();
          memoryRef._objFallback.add(idx);
        }
      }
      return p;
    },
    unmarkObject(memoryRef, p) {
      if (!memoryRef) return;
      const idx = Number(p);
      if (idx >= 0 && (idx & 7) === 0) {
        const bits = memoryRef._objBits;
        if (!bits) return;
        const bit = idx >>> 3;
        const byteIdx = bit >>> 3;
        if (byteIdx < bits.length) bits[byteIdx] &= ~(1 << (bit & 7));
      } else if (memoryRef._objFallback) {
        memoryRef._objFallback.delete(idx);
      }
    },
    isManagedObject(memoryRef, p) {
      if (!memoryRef) return false;
      if (memoryRef._fltBase && p >= memoryRef._fltBase && p < memoryRef._fltEnd && ((p - memoryRef._fltBase) & 15) === 8) {
        const dv = ny.dv(memoryRef);
        return dv.getInt32(p - 8, true) === 110;
      }
      if (memoryRef._fltRangesPtr) {
        const bytes = ny.u8(memoryRef);
        const rp = memoryRef._fltRangesPtr;
        if (bytes.byteLength >= rp + 136) {
          const u32 = memoryRef._u32;
          const ri = rp >>> 2;
          const cnt = u32[ri];
          for (let i = 1; i < cnt && i < 16; i++) {
            const lo = u32[ri + 2 + i * 2], hi = u32[ri + 3 + i * 2];
            if (p >= lo && p < hi && ((p - lo) & 15) === 8) {
              return memoryRef._dv.getInt32(p - 8, true) === 110;
            }
          }
        }
      }
      if (memoryRef._strRangesPtr) {
        const bytes = ny.u8(memoryRef);
        const sp = memoryRef._strRangesPtr;
        if (bytes.byteLength >= sp + 136) {
          const u32 = memoryRef._u32;
          const si = sp >>> 2;
          const cnt = u32[si];
          for (let i = 0; i < cnt && i < 16; i++) {
            const lo = u32[si + 2 + i * 2], hi = u32[si + 3 + i * 2];
            if (p >= lo + 16 && p < hi && (p & 7) === 0) {
              return memoryRef._dv.getInt32(p - 8, true) === 120;
            }
          }
        }
      }
      if (p >= 0 && (p & 7) === 0) {
        const bits = memoryRef._objBits;
        if (!bits) return false;
        const bit = p >>> 3;
        const byteIdx = bit >>> 3;
        return byteIdx < bits.length && (bits[byteIdx] & (1 << (bit & 7))) !== 0;
      }
      return memoryRef._objFallback ? memoryRef._objFallback.has(p) : false;
    },
    NY_TBUF_TUPLE_MAGIC: 0x4e59544255465450n,
    tbufTag(memoryRef, p) {
      const t = globalThis.__nyWebTbufs && globalThis.__nyWebTbufs[p];
      if (t) return t.isTuple ? 103n : 100n;
      if (!memoryRef || p <= 32 || (p & 7) !== 0) return 0n;
      const bytes = ny.u8(memoryRef);
      if (p > bytes.byteLength) return 0n;
      const dv = memoryRef._dv;
      const m = dv.getBigInt64(p - 32, true);
      if (m !== 0x4e59544255464d47n && m !== 0x4e59544255465450n) return 0n;
      const stride = Number(dv.getBigInt64(p - 16, true));
      const cap = Number(dv.getBigInt64(p - 8, true));
      const count = Number(dv.getBigInt64(p - 24, true));
      if ((stride !== 8 && stride !== 24) || cap < 0 || count < 0 || count > cap || p + cap * stride > bytes.byteLength)
        return 0n;
      return m === 0x4e59544255465450n ? 103n : 100n;
    },
    getTbuf(memoryRef, p) {
      let t = globalThis.__nyWebTbufs && globalThis.__nyWebTbufs[p];
      if (t) return t;
      if (!memoryRef || p <= 32 || (p & 7) !== 0) return null;
      const bytes = ny.u8(memoryRef);
      if (p > bytes.byteLength) return null;
      const dv = memoryRef._dv;
      const m = dv.getBigInt64(p - 32, true);
      if (m !== 0x4e59544255464d47n && m !== 0x4e59544255465450n) return null;
      const count = Number(dv.getBigInt64(p - 24, true));
      const stride = Number(dv.getBigInt64(p - 16, true));
      const cap = Number(dv.getBigInt64(p - 8, true));
      if ((stride !== 8 && stride !== 24) || cap < 0 || count < 0 || count > cap || p + cap * stride > bytes.byteLength)
        return null;
      if (memoryRef._tbufCtlPtr && p >= 48 && (p & 15) === 0) {
        const u32 = memoryRef._u32;
        const ctl = memoryRef._tbufCtlPtr >>> 2;
        if (u32[ctl + 2] > 0 && p >= u32[ctl + 4] + 48 && p < u32[ctl + 5]) {
          const bi = (p - 48) >>> 2;
          if (u32[bi + 1] === 0x5442504c) u32[bi] = (u32[bi] | 0x80000000) >>> 0;
        }
      }
      t = { ptr: p, count, capacity: cap, stride, memCapacity: cap, values: [], hasHeader: true };
      if (m === 0x4e59544255465450n) t.isTuple = true;
      globalThis.__nyWebTbufs ||= Object.create(null);
      globalThis.__nyWebTbufs[p] = t;
      return t;
    },
    pinYoung(memoryRef, value, ownerDictPtr = 0) {
      if (!memoryRef || !memoryRef._gcWarmupHeap) return;
      const p = typeof value === "bigint" ? Number(value) : Number(value || 0);
      if (p < memoryRef._gcWarmupHeap || (p & 7) !== 0) return;
      if (ownerDictPtr) {
        if (!memoryRef._youngDicts || !memoryRef._youngDicts.has(ownerDictPtr)) {
          (memoryRef._youngRefDicts ||= new Set()).add(ownerDictPtr);
        }
        return;
      }
      if (memoryRef._pinFlt) memoryRef._pinFlt(p);
    },
    int(v) {
      if (typeof v !== "bigint") return Number(v || 0);
      const x = BigInt.asIntN(64, v);
      return Number((x & 1n) === 1n ? (x >> 1n) : x);
    },
    tag(v) { return (BigInt(Math.trunc(Number(v) || 0)) << 1n) | 1n; },
    // ny --wasm function value: 2*slot + 0x60000000, ABI marks in bits 58-62.
    isFnValue(v) {
      const b = typeof v === "bigint" ? v : BigInt(v);
      if (b >= 0n && b < 0x60000000n) return false;
      const low = BigInt.asUintN(64, b) & 0x83ffffffffffffffn;
      return low >= 0x60000000n && low < 0x80000000n && (low & 1n) === 0n;
    },
    bool(v) { return v ? NY_TRUE : NY_FALSE; },
    // Views are cached without calling Memory.prototype.buffer on every access;
    // after memory.grow detaches the old buffer, byteLength drops to 0.
    _refreshViews(memoryRef) {
      const buf = (memoryRef.memory || fallbackMemory).buffer;
      memoryRef._u8buf = buf;
      memoryRef._u8 = new Uint8Array(buf);
      memoryRef._dv = new DataView(buf);
      memoryRef._f32 = new Float32Array(buf);
      memoryRef._u32 = new Uint32Array(buf);
      memoryRef._i32 = new Int32Array(buf);
      memoryRef._bufLen = buf.byteLength;
      return memoryRef._u8;
    },
    u8(memoryRef) {
      const u = memoryRef._u8;
      if (u && u.byteLength !== 0) return u;
      return ny._refreshViews(memoryRef);
    },
    dv(memoryRef) {
      const u = memoryRef._u8;
      if (u && u.byteLength !== 0) return memoryRef._dv;
      ny._refreshViews(memoryRef);
      return memoryRef._dv;
    },
    f32(memoryRef) {
      const u = memoryRef._u8;
      if (u && u.byteLength !== 0) return memoryRef._f32;
      ny._refreshViews(memoryRef);
      return memoryRef._f32;
    },
    tagof(memoryRef, value) {
      if (typeof value === "bigint") {
        if ((value & 1n) === 1n) return 0n;
        const v = (value >= 0n && value < 0x100000000n) ? value : BigInt.asIntN(64, value);
        if (v <= 8n || v >= 0x100000000n) return 0n;
        const p = Number(v);
        const dv = ny.dv(memoryRef);
        if (p > dv.byteLength) return 0n;
        const tt = ny.tbufTag(memoryRef, p);
        if (tt) return tt;
        if (!ny.isManagedObject(memoryRef, p)) return 0n;
        const hi = dv.getInt32(p - 4, true);
        if (hi === 0) {
          const lo = dv.getInt32(p - 8, true);
          if (lo === 110) return 110n;
          if (lo === 120) return 120n;
          if (lo === 121) return 121n;
          if (lo === 100) return 100n;
          if (lo === 103) return 103n;
          if (lo === 101) return 101n;
          if (lo === 102) return 102n;
          return BigInt(lo >>> 0);
        }
        return dv.getBigInt64(p - 8, true);
      }
      const v = BigInt.asIntN(64, BigInt(value || 0));
      if ((v & 1n) === 1n || v <= 8n) return 0n;
      const p = Number(v);
      const dv = ny.dv(memoryRef);
      if (p > dv.byteLength) return 0n;
      const tt = ny.tbufTag(memoryRef, p);
      if (tt) return tt;
      if (!ny.isManagedObject(memoryRef, p)) return 0n;
      return dv.getBigInt64(p - 8, true);
    },
    isFloat(memoryRef, value) {
      if (typeof value === "number") return true;
      const v = BigInt.asIntN(64, BigInt(value || 0));
      if ((v & 1n) === 1n) return false;
      return ny.tagof(memoryRef, v) === 110n;
    },
    text(memoryRef, ptr, len) {
      const p = ny.ptr(ptr);
      let n = Number(len || 0);
      if (typeof len === "bigint" && (len & 1n) === 1n) n = Number(len >> 1n);
      if (n <= 0 && memoryRef._internedStrings) {
        const cached = memoryRef._internedStrings.get(p);
        if (cached !== undefined) return cached;
      }
      if (n <= 0 && p > 16) {
        try {
          const taggedLen = ny.dv(memoryRef).getBigInt64(p - 16, true);
          n = (taggedLen & 1n) === 1n ? Number(taggedLen >> 1n) : Number(taggedLen);
        } catch (_) { n = 0; }
      }
      if (p <= 0 || n <= 0) return "";
      return dec.decode(ny.u8(memoryRef).subarray(p, p + n));
    },
    valueToString(memoryRef, value) {
      const v = BigInt.asIntN(64, BigInt(value || 0));
      if (v === 0n) return "nil";
      if (v === NY_TRUE) return "true";
      if (v === NY_FALSE) return "false";
      const tag = ny.tagof(memoryRef, v);
      if (tag === 120n || tag === 121n) return ny.text(memoryRef, v, 0);
      if ((tag === 100n || tag === 103n) && globalThis.__nyTbufText && globalThis.__nyWebTbufs[ny.ptr(v)])
        return globalThis.__nyTbufText(v);
      if (tag === 100n) return `[list ${ny.listLen(memoryRef, v)}]`;
      if (ny.isFloat(memoryRef, v)) return String(ny.flt(memoryRef, v));
      if ((v & 1n) === 1n) return String(Number(v >> 1n));
      return String(Number(v));
    },
    equal(memoryRef, a, b) {
      const left = BigInt.asIntN(64, BigInt(a || 0));
      const right = BigInt.asIntN(64, BigInt(b || 0));
      if (left === right) return true;
      if (ny.isFloat(memoryRef, left) || ny.isFloat(memoryRef, right))
        return ny.numeric(memoryRef, left) === ny.numeric(memoryRef, right);
      const leftTag = ny.tagof(memoryRef, left);
      const rightTag = ny.tagof(memoryRef, right);
      if ((leftTag === 120n || leftTag === 121n) &&
          (rightTag === 120n || rightTag === 121n))
        return ny.text(memoryRef, left, 0) === ny.text(memoryRef, right, 0);
      return false;
    },
    alloc(memoryRef, bytes) {
      const n = Math.max(1, Number(bytes || 0));
      let p = memoryRef.heapTop || 1048576;
      p = Math.ceil(p / 16) * 16;
      if (memoryRef.asyncifyStart && p < memoryRef.asyncifyEnd &&
          p + n > memoryRef.asyncifyStart) {
        p = Math.ceil(memoryRef.asyncifyEnd / 16) * 16;
      }
      const next = p + n;
      let bufLen = memoryRef._bufLen || 0;
      if (!memoryRef._u8 || memoryRef._u8.byteLength === 0) {
        ny._refreshViews(memoryRef);
        bufLen = memoryRef._bufLen;
      }
      if (next > bufLen) {
        const mem = memoryRef.memory || fallbackMemory;
        const need = Math.ceil((next - bufLen) / 65536);
        // Every grow detaches all of the renderer's typed views. Amortise
        // small allocations, retrying exactly at the module's memory cap.
        try { mem.grow(Math.max(256, need)); } catch (_) {
          try { mem.grow(Math.max(16, need)); } catch (_) {
            try { mem.grow(need); } catch (_) { throw new RangeError("Wasm heap exhausted"); }
          }
        }
        if (typeof _perf !== "undefined" && _perf) _perf.startup.wasmGrowCount++;
        ny._refreshViews(memoryRef);
      }
      memoryRef.heapTop = next;
      memoryRef.allocCount = (memoryRef.allocCount || 0) + 1;
      return p;
    },
    writeI64(memoryRef, off, value) {
      ny.dv(memoryRef).setBigInt64(Number(off), BigInt.asIntN(64, BigInt(value || 0)), true);
    },
    readI64(memoryRef, off) {
      const p = Number(off);
      const dv = ny.dv(memoryRef);
      if (p < 0 || p + 8 > dv.byteLength) return 0n;
      return dv.getBigInt64(p, true);
    },
    string(memoryRef, text) {
      const bytes = enc.encode(String(text ?? ""));
      const p = ny.alloc(memoryRef, bytes.length + 17) + 16;
      const mem = ny.u8(memoryRef);
      const view = memoryRef._dv;
      view.setBigInt64(p - 16, BigInt((bytes.length << 1) | 1), true);
      view.setBigInt64(p - 8, 120n, true);
      mem.set(bytes, p);
      mem[p + bytes.length] = 0;
      ny.markObject(memoryRef, p);
      return BigInt(p);
    },
    bytesString(memoryRef, bytes) {
      const p = ny.alloc(memoryRef, bytes.length + 17) + 16;
      const mem = ny.u8(memoryRef);
      const view = memoryRef._dv;
      view.setBigInt64(p - 16, BigInt((bytes.length << 1) | 1), true);
      view.setBigInt64(p - 8, 120n, true);
      mem.set(bytes, p);
      mem[p + bytes.length] = 0;
      ny.markObject(memoryRef, p);
      return BigInt(p);
    },
    NY_TBUF_MAGIC: 0x4e59544255464d47n,
    tbufWriteHeader(memoryRef, table) {
      if (!table || !table.hasHeader) return;
      const p = table.ptr;
      const view = ny.dv(memoryRef);
      view.setBigInt64(p - 32, table.isTuple ? ny.NY_TBUF_TUPLE_MAGIC : ny.NY_TBUF_MAGIC, true);
      view.setBigInt64(p - 24, BigInt(table.count), true);
      view.setBigInt64(p - 16, BigInt(table.stride || 8), true);
      view.setBigInt64(p - 8, BigInt(table.capacity || table.count), true);
    },
    tbufWriteCount(memoryRef, table) {
      if (!table || !table.hasHeader) return;
      ny.writeI64(memoryRef, table.ptr - 24, BigInt(table.count));
    },
    tbufSyncCount(memoryRef, table) {
      if (!table) return 0;
      if (table.hasHeader) {
        const dv = ny.dv(memoryRef);
        const hdrPtr = table.ptr - 24;
        const hdrHi = dv.getInt32(hdrPtr + 4, true);
        if (hdrHi === 0) {
          const hdrCount = dv.getUint32(hdrPtr, true);
          const maxCount = table.capacity || table.memCapacity || hdrCount;
          if (hdrCount <= maxCount && hdrCount !== table.count) {
            table.count = hdrCount;
            if (table.values.length > hdrCount) table.values.length = hdrCount;
          }
        }
      }
      return table.count;
    },
    tbufAlloc(memoryRef, count, capacity, stride, values, isTuple = false) {
      const n = Math.max(0, Math.trunc(Number(count) || 0));
      const s = Math.max(1, Math.trunc(Number(stride) || 8));
      const cap = Math.max(8, Math.trunc(Number(capacity) || 0), n);
      const p = ny.alloc(memoryRef, Math.max(32, cap * s) + 32) + 32;
      ny.u8(memoryRef).fill(0, p, p + cap * s);
      const entry = {
        ptr: p,
        count: n,
        capacity: cap,
        stride: s,
        memCapacity: cap,
        values: values || (n > 0 ? Array(n).fill(0n) : []),
        hasHeader: true,
      };
      if (isTuple) entry.isTuple = true;
      ny.tbufWriteHeader(memoryRef, entry);
      globalThis.__nyWebTbufs ||= Object.create(null);
      globalThis.__nyWebTbufs[p] = entry;
      return entry;
    },
    list(memoryRef, cap) {
      const n = Math.max(0, Math.trunc(Number(cap) || 0));
      return BigInt(ny.tbufAlloc(memoryRef, 0, Math.max(8, n), 8, []).ptr);
    },
    listLen(memoryRef, list) {
      const p = ny.ptr(list);
      if (p <= 0) return 0;
      const table = ny.getTbuf(memoryRef, p);
      if (table) return ny.tbufSyncCount(memoryRef, table);
      const v = ny.readI64(memoryRef, p);
      return (v & 1n) === 1n ? Number(v >> 1n) : Number(v);
    },
    listCap(memoryRef, list) {
      const p = ny.ptr(list);
      if (p <= 0) return 0;
      const table = ny.getTbuf(memoryRef, p);
      if (table) return table.capacity || ny.tbufSyncCount(memoryRef, table);
      const v = ny.readI64(memoryRef, p + 8);
      return (v & 1n) === 1n ? Number(v >> 1n) : Number(v);
    },
    listSetLen(memoryRef, list, len) {
      const p = ny.ptr(list);
      if (p <= 0) return 0n;
      const tagged = ny.tag(ny.int(len));
      const table = ny.getTbuf(memoryRef, p);
      if (table) {
        table.count = Math.max(0, ny.int(len));
        while (table.values.length < table.count) table.values.push(0n);
        ny.tbufWriteCount(memoryRef, table);
        return tagged;
      }
      ny.writeI64(memoryRef, p, tagged);
      return tagged;
    },
    listGet(memoryRef, list, idx, fallback = 0n) {
      const p = ny.ptr(list);
      const i = ny.int(idx);
      if (p <= 0) return fallback || 0n;
      const table = ny.getTbuf(memoryRef, p);
      if (table) {
        const count = ny.tbufSyncCount(memoryRef, table);
        if (i < 0 || i >= count) return fallback || 0n;
        // Matrix and vector literals may contain 24-byte typed descriptors.
        // Share the runtime decoder so the value/tag words never become pixels.
        if (table.stride >= 24 && memoryRef.readTyped) return memoryRef.readTyped(table, i) ?? fallback;
        const raw = i < (table.memCapacity || 0) ? ny.readI64(memoryRef, table.ptr + i * 8) : BigInt(table.values[i] || 0n);
        const v = BigInt.asIntN(64, raw);
        if (v === 0n) return 1n;
        if (ny.isFnValue(v)) return v;
        const u = BigInt.asUintN(64, v);
        const pointer = Number(v);
        if (u >= 4096n) {
          if (ny.tbufTag(memoryRef, pointer) || globalThis.__nyWebDicts[pointer]) return v;
          if ((v & 1n) === 0n && ny.tagof(memoryRef, v) !== 0n) return v;
        }
        return BigInt.asIntN(64, (v << 1n) | 1n);
      }
      if (i < 0 || i >= ny.listLen(memoryRef, list)) return fallback || 0n;
      return ny.readI64(memoryRef, p + 16 + i * 8);
    },
    listSet(memoryRef, list, idx, value) {
      const p = ny.ptr(list);
      const i = ny.int(idx);
      if (p <= 0 || i < 0) return value || 0n;
      const table = ny.getTbuf(memoryRef, p);
      if (table) {
        ny.pinYoung(memoryRef, value);
        ny.tbufSyncCount(memoryRef, table);
        let stored = BigInt.asIntN(64, BigInt(value || 0));
        if ((stored & 1n) === 1n) stored >>= 1n;
        if (i < (table.memCapacity || 0)) ny.writeI64(memoryRef, table.ptr + i * 8, stored);
        while (table.values.length <= i) table.values.push(0n);
        table.values[i] = stored;
        table.count = Math.max(table.count, i + 1);
        ny.tbufWriteCount(memoryRef, table);
        return value || 0n;
      }
      ny.writeI64(memoryRef, p + 16 + i * 8, value);
      return value || 0n;
    },
    listAppend(memoryRef, list, value) {
      const p = ny.ptr(list);
      if (p <= 0) return list;
      const table = ny.getTbuf(memoryRef, p);
      if (table) {
        const at = ny.tbufSyncCount(memoryRef, table);
        table.count = at + 1;
        let stored = BigInt.asIntN(64, BigInt(value || 0));
        if ((stored & 1n) === 1n) stored >>= 1n;
        table.values[at] = stored;
        if (at < (table.memCapacity || 0)) ny.writeI64(memoryRef, table.ptr + at * 8, stored);
        table.capacity = Math.max(table.capacity || 0, table.count);
        ny.tbufWriteHeader(memoryRef, table);
        return list;
      }
      let len = ny.listLen(memoryRef, list);
      let cap = ny.listCap(memoryRef, list);
      if (len >= cap) {
        const nextCap = Math.max(cap === 0 ? 8 : cap * 2, len + 1);
        const out = ny.list(memoryRef, nextCap);
        for (let i = 0; i < len; i++) ny.listSet(memoryRef, out, ny.tag(i), ny.readI64(memoryRef, p + 16 + i * 8));
        ny.writeI64(memoryRef, ny.ptr(out), ny.tag(len));
        list = out;
        p = ny.ptr(list);
      }
      ny.writeI64(memoryRef, p + 16 + len * 8, value);
      ny.writeI64(memoryRef, p, ny.tag(len + 1));
      return list;
    },
    fltBox(memoryRef, bits) {
      const p = ny.alloc(memoryRef, 16) + 8;
      const view = ny.dv(memoryRef);
      view.setBigInt64(p - 8, 110n, true);
      view.setBigInt64(p, BigInt.asIntN(64, BigInt(bits)), true);
      ny.markObject(memoryRef, p);
      return BigInt(p);
    },
    fltBits(memoryRef, value) {
      const v = BigInt.asIntN(64, BigInt(value || 0));
      if ((v & 1n) === 1n) {
        SCRATCH.setFloat64(0, Number(v >> 1n), true);
        return SCRATCH.getBigInt64(0, true);
      }
      const p = Number(v);
      if (p > 0 && p + 8 <= (memoryRef.memory || fallbackMemory).buffer.byteLength) {
        return ny.dv(memoryRef).getBigInt64(p, true);
      }
      return 0n;
    },
    flt(memoryRef, value) {
      if (typeof value === "bigint" && (value & 1n) === 0n) {
        const p = Number(BigInt.asIntN(64, value));
        const dv = ny.dv(memoryRef);
        return p > 0 && p + 8 <= dv.byteLength ? dv.getFloat64(p, true) : 0;
      }
      const bits = ny.fltBits(memoryRef, value);
      SCRATCH.setBigInt64(0, bits, true);
      return SCRATCH.getFloat64(0, true);
    },
    fltFromNumber(memoryRef, value) {
      SCRATCH.setFloat64(0, Number(value) || 0, true);
      return ny.fltBox(memoryRef, SCRATCH.getBigInt64(0, true));
    },
    numeric(memoryRef, value) {
      if (typeof value === "number") return value;
      return ny.isFloat(memoryRef, value) ? ny.flt(memoryRef, value) : ny.int(value);
    },
    numericResult(memoryRef, value, preferFloat) {
      return preferFloat ? ny.fltFromNumber(memoryRef, value) : ny.tag(value);
    },
  };

  function rgba(color) {
    const c = Number(color || 0) >>> 0;
    const a = ((c >>> 24) & 255) / 255 || 1;
    return `rgba(${c & 255},${(c >>> 8) & 255},${(c >>> 16) & 255},${a})`;
  }

  function makeWebImports(meta, memoryRef) {
    globalThis.__nyWebDicts ||= Object.create(null);
    globalThis.__nyWebTbufs ||= Object.create(null);
    globalThis.__nyWebNextDict ||= 0x70000000;
    const cString = (value) => {
      const p = ny.ptr(value);
      if (p <= 0) return "";
      const bytes = ny.u8(memoryRef);
      let end = p;
      while (end < bytes.length && bytes[end] !== 0) end++;
      return dec.decode(bytes.subarray(p, end));
    };
    const webObjectTags = new Set([100n, 101n, 102n, 103n, 104n, 105n, 106n,
      107n, 108n, 110n, 111n, 120n, 121n, 122n, 130n, 131n, 150n]);
    const isManagedWebPointer = (value) => {
      const p = ny.ptr(value);
      if (globalThis.__nyWebDicts[p] || globalThis.__nyWebTbufs[p]) return true;
      const memory = ny.u8(memoryRef);
      if (!Number.isSafeInteger(p) || p < 16 || p + 8 > memory.byteLength) return false;
      return webObjectTags.has(ny.tagof(memoryRef, value));
    };
    const anyToI64 = (value) => {
      if (typeof value !== "bigint") return 0n;
      const v = BigInt.asIntN(64, value);
      if ((v & 1n) === 1n) return v >> 1n;
      if (isManagedWebPointer(v)) return v;
      return v;
    };
    return {
      ny_web_canvas_width: () => BigInt(stage.width),
      ny_web_canvas_height: () => BigInt(stage.height),
      ny_web_time: () => performance.now() / 1000,
      ny_web_key_down: (code) => ny.tag(input.codes.has(Number(code)) ? 1 : 0),
      ny_web_mouse_down: () => ny.tag(input.buttons.has(0) ? 1 : 0),
      ny_web_mouse_x: () => ny.tag(input.mouse[0]),
      ny_web_mouse_y: () => ny.tag(input.mouse[1]),
      ny_web_clear: (r, g, b, a) => {
        frameTouched = true;
        setStageSize();
        ctx.fillStyle = `rgba(${Math.round(Number(r) * 255)},${Math.round(Number(g) * 255)},${Math.round(Number(b) * 255)},${Number(a)})`;
        ctx.fillRect(0, 0, stage.width, stage.height);
        return 0n;
      },
      ny_web_rect: (x, y, w, h, color) => {
        frameTouched = true;
        ctx.fillStyle = rgba(color);
        ctx.fillRect(Number(x), Number(y), Number(w), Number(h));
        return 0n;
      },
      ny_web_rect_f: (x, y, w, h, r, g, b, a) => {
        frameTouched = true;
        ctx.fillStyle = `rgba(${Math.round(Number(r) * 255)},${Math.round(Number(g) * 255)},${Math.round(Number(b) * 255)},${Number(a)})`;
        ctx.fillRect(Number(x), Number(y), Number(w), Number(h));
        return 0n;
      },
      ny_web_line: (x0, y0, x1, y1, color, width = 1) => {
        frameTouched = true;
        ctx.strokeStyle = rgba(color);
        ctx.lineWidth = Math.max(1, Number(width) || 1);
        ctx.beginPath();
        ctx.moveTo(Number(x0), Number(y0));
        ctx.lineTo(Number(x1), Number(y1));
        ctx.stroke();
        return 0n;
      },
      ny_web_text: (ptr, len, x, y, size, color) => {
        frameTouched = true;
        ctx.fillStyle = rgba(color);
        ctx.font = `${Math.max(8, Math.round(Number(size) || 14))}px 'Nytrix Monocraft', ui-monospace, monospace`;
        ctx.textBaseline = "top";
        ctx.fillText(ny.text(memoryRef, ptr, len), Number(x), Number(y));
        return 0n;
      },
      ny_web_log: (ptr, len) => resetOutput([meta.source, ny.text(memoryRef, ptr, len)]),
      ny_web_present: () => { framePresented = true; present(); return 0n; },
      ny_web_present_rgba: (pixels, width, height) => {
        presentPixels(memoryRef, pixels, width, height);
        return 0n;
      },
    };
  }

  // Surface imports use raw Wasm numbers, including odd dimensions and
  // strides. All draws target the same RGBA storage used by get_pixel.
  function makeSurfaceImports(memoryRef) {
    const fonts = new Map();
    const masks = new Map();
    const scratch = document.createElement("canvas");
    const pen = scratch.getContext("2d", { willReadFrequently: true });
    function surface(p, w, h) {
      const start = Number(p), size = w * h;
      const u8 = ny.u8(memoryRef);
      const buffer = u8.buffer;
      if (start <= 0 || start % 4 || w <= 0 || h <= 0 || size > (buffer.byteLength - start) / 4)
        throw new RangeError("Invalid surface bounds");
      let s = memoryRef.surface;
      if (!s || s.start !== start || s.w !== w || s.h !== h) {
        const nb = Math.ceil(h / 32);
        s = { start, w, h, buf: buffer, u32: new Uint32Array(buffer, start, size),
          solidColor: null, solidFillU32: 0, pendingSolidFill: false,
          cleanAfter3d: false, dirtyY0: h, dirtyY1: 0, prevDirtyY0: h, prevDirtyY1: 0,
          dirtyBands: new Uint8Array(nb), prevDirtyBands: new Uint8Array(nb) };
        memoryRef.surface = s;
      } else if (s.buf !== buffer || s.u32.byteLength === 0) {
        s.buf = buffer;
        s.u32 = new Uint32Array(buffer, start, size);
      }
      return s.u32;
    }
    function materializeSolid(s, dst) {
      if (s && s.pendingSolidFill) {
        dst.fill(s.solidFillU32);
        s.pendingSolidFill = false;
      }
    }
    function markDirty(s, y0, y1) {
      if (!s || y1 <= y0) return;
      s.solidColor = null;
      s.cleanAfter3d = false;
      const cy0 = Math.max(0, y0), cy1 = Math.min(s.h, y1);
      if (cy0 < s.dirtyY0) s.dirtyY0 = cy0;
      if (cy1 > s.dirtyY1) s.dirtyY1 = cy1;
      if (s.dirtyBands && cy1 > cy0) {
        const b0 = cy0 >>> 5, b1 = (cy1 - 1) >>> 5;
        for (let b = b0; b <= b1; b++) s.dirtyBands[b] = 1;
      }
    }
    function over(dst, src, a) {
      if (a === 255) return src;
      if (!a) return dst;
      const b = (dst >>> 24) * (255 - a) / 255;
      const alpha = a + b;
      const inv = 1 / alpha;
      const r = (((src & 255) * a + (dst & 255) * b) * inv + 0.5) | 0;
      const g = ((((src >>> 8) & 255) * a + ((dst >>> 8) & 255) * b) * inv + 0.5) | 0;
      const bl = ((((src >>> 16) & 255) * a + ((dst >>> 16) & 255) * b) * inv + 0.5) | 0;
      return r | (g << 8) | (bl << 16) | (((alpha + 0.5) | 0) << 24);
    }
    function rectangle(data, w, x0, y0, x1, y1, color, blend) {
      if (x1 <= x0 || y1 <= y0) return;
      const alpha = color >>> 24;
      if (blend && !alpha) return;
      if (!blend || alpha === 255) {
        if (x0 === 0 && x1 === w) data.fill(color, w * y0, w * y1);
        else for (let y = y0; y < y1; y++) data.fill(color, w * y + x0, w * y + x1);
      } else {
        for (let y = y0; y < y1; y++)
          for (let i = y * w + x0, end = y * w + x1; i < end; i++) data[i] = over(data[i], color, alpha);
      }
    }
    function layout(id, text, spacing) {
      const font = fonts.get(Number(id));
      if (!font) return null;
      pen.font = font.css;
      pen.letterSpacing = spacing + "px";
      const value = ny.text(memoryRef, text, 0);
      return { value, width: Math.ceil(pen.measureText(value).width), height: font.size };
    }
    return {
      ny_web_surface_fill: (p, width, height, x0, y0, x1, y1, color) => {
        const w = Number(width), h = Number(height);
        const ix0 = Math.max(0, Number(x0)), iy0 = Math.max(0, Number(y0));
        const ix1 = Math.min(w, Number(x1)), iy1 = Math.min(h, Number(y1));
        const c = Number(color);
        const dst = surface(p, w, h);
        const s = memoryRef.surface;
        if (s && ix0 === 0 && iy0 === 0 && ix1 === w && iy1 === h) {
          s.solidColor = [(c & 255) / 255, ((c >>> 8) & 255) / 255, ((c >>> 16) & 255) / 255, (c >>> 24) / 255];
          s.solidFillU32 = c >>> 0;
          s.pendingSolidFill = true;
          s.cleanAfter3d = false;
          s.prevDirtyY0 = s.dirtyY0;
          s.prevDirtyY1 = s.dirtyY1;
          if (s.dirtyBands && s.prevDirtyBands) {
            s.prevDirtyBands.set(s.dirtyBands);
            s.dirtyBands.fill(0);
          }
          s.dirtyY0 = h;
          s.dirtyY1 = 0;
          return 1n;
        }
        materializeSolid(s, dst);
        rectangle(dst, w, ix0, iy0, ix1, iy1, c, false);
        markDirty(s, iy0, iy1);
        return 1n;
      },
      ny_web_surface_rects: (p, width, height, records, count, stride, left, top, right, bottom) => {
        const w = Number(width), h = Number(height);
        const dst = surface(p, w, h);
        const s = memoryRef.surface;
        materializeSolid(s, dst);
        const src = ny.dv(memoryRef);
        const step = Number(stride), n = Number(count), start = Number(records);
        if (step < 20 || start <= 0 || n < 1 || start + (n - 1) * step + 20 > src.byteLength) return 0n;
        const l = Math.max(0, Number(left)), t = Math.max(0, Number(top));
        const r = Math.min(w, Number(right)), b = Math.min(h, Number(bottom));
        let dy0 = h, dy1 = 0;
        for (let i = 0, at = start; i < n; i++, at += step) {
          const x = src.getFloat32(at, true), y = src.getFloat32(at + 4, true);
          const dx = src.getFloat32(at + 8, true), dy = src.getFloat32(at + 12, true);
          if (!(dx > 0 && dy > 0)) continue;
          const ry0 = Math.max(t, Math.floor(y)), ry1 = Math.min(b, Math.ceil(y + dy));
          if (ry1 > ry0) {
            if (ry0 < dy0) dy0 = ry0;
            if (ry1 > dy1) dy1 = ry1;
          }
          rectangle(dst, w, Math.max(l, Math.floor(x)), ry0,
            Math.min(r, Math.ceil(x + dx)), ry1, src.getUint32(at + 16, true), true);
        }
        markDirty(s, dy0, dy1);
        return count;
      },
      ny_web_surface_font: (path, size) => {
        const name = ny.text(memoryRef, path, 0);
        const face = assetFonts.get(name) || assetFonts.get(name.split("/").pop());
        const px = Math.min(512, Math.max(1, Number(size)));
        const id = nextFontId++;
        fonts.set(id, { size: px, css: px + "px " + (face ? face.family : "monospace") });
        return BigInt(id);
      },
      ny_web_surface_font_free: id => BigInt(fonts.delete(Number(id))),
      ny_web_surface_width: (id, text, spacing) => layout(id, text, spacing)?.width || 0,
      ny_web_surface_height: id => fonts.get(Number(id))?.size || 0,
      ny_web_surface_text: (p, width, height, id, text, x, y, color, spacing) => {
        const line = layout(id, text, spacing);
        if (!line || !line.width || line.width > 16384) return 0n;
        const key = `${Number(id)}:${spacing}:${line.value}`;
        let mask = masks.get(key);
        if (!mask) {
          if (scratch.width < line.width) scratch.width = line.width;
          if (scratch.height < line.height) scratch.height = line.height;
          pen.clearRect(0, 0, line.width, line.height);
          pen.font = fonts.get(Number(id)).css;
          pen.letterSpacing = spacing + "px";
          pen.textBaseline = "middle";
          pen.fillText(line.value, 0, line.height / 2);
          mask = pen.getImageData(0, 0, line.width, line.height).data;
          if (mask.length <= 262144) {
            if (masks.size >= 256) masks.delete(masks.keys().next().value);
            masks.set(key, mask);
          }
        }
        const w = Number(width), h = Number(height), ink = Number(color);
        const dst = surface(p, w, h);
        const s = memoryRef.surface;
        materializeSolid(s, dst);
        x = Math.round(x); y = Math.round(y);
        const r0 = Math.max(0, -y), r1 = Math.min(line.height, h - y);
        for (let row = r0; row < r1; row++) {
          for (let col = Math.max(0, -x); col < Math.min(line.width, w - x); col++) {
            const a = mask[(row * line.width + col) * 4 + 3];
            const at = (y + row) * w + x + col;
            if (a) dst[at] = over(dst[at], ink, Math.round(a * (ink >>> 24) / 255));
          }
        }
        markDirty(s, y + r0, y + r1);
        return 1n;
      },
    };
  }

  function makeUiImports(memoryRef, asyncifyRef) {
    const bool = (value) => ny.bool(Boolean(value));
    const color = (value, fallback) => {
      if (ny.listLen(memoryRef, value) >= 3) {
        const channel = (index, fallback) => {
          const item = ny.listGet(memoryRef, value, ny.tag(index), 0n);
          return Math.max(0, Math.min(1, item === 0n ? fallback : ny.numeric(memoryRef, item)));
        };
        return `rgba(${Math.round(channel(0, 0) * 255)},${Math.round(channel(1, 0) * 255)},${Math.round(channel(2, 0) * 255)},${channel(3, 1)})`;
      }
      return value === 1n ? fallback : rgba(ny.int(value));
    };
    const list2f = (x, y) => {
      const out = ny.list(memoryRef, 2);
      ny.listSetLen(memoryRef, out, 2);
      ny.listSet(memoryRef, out, ny.tag(0), ny.fltFromNumber(memoryRef, x));
      ny.listSet(memoryRef, out, ny.tag(1), ny.fltFromNumber(memoryRef, y));
      return BigInt(out);
    };
    const list2i = (x, y) => {
      const out = ny.list(memoryRef, 2);
      ny.listSetLen(memoryRef, out, 2);
      ny.listSet(memoryRef, out, ny.tag(0), ny.tag(x));
      ny.listSet(memoryRef, out, ny.tag(1), ny.tag(y));
      return BigInt(out);
    };
    const list4f = (v0, v1, v2, v3) => {
      const out = ny.list(memoryRef, 4);
      ny.listSetLen(memoryRef, out, 4);
      ny.listSet(memoryRef, out, ny.tag(0), ny.fltFromNumber(memoryRef, v0));
      ny.listSet(memoryRef, out, ny.tag(1), ny.fltFromNumber(memoryRef, v1));
      ny.listSet(memoryRef, out, ny.tag(2), ny.fltFromNumber(memoryRef, v2));
      ny.listSet(memoryRef, out, ny.tag(3), ny.fltFromNumber(memoryRef, v3));
      return BigInt(out);
    };
    const imports = {
      "core.os.render.init_window": () => ny.tag(1),
      "core.os.render.close_window": () => { asyncifyRef.closed = true; return NY_TRUE; },
      "core.os.render.window.set_window_fullscreen": (_win, enabled) => bool(requestFullscreen(ny.int(enabled) !== 0)),
      "core.os.render.window.is_window_fullscreen": () => bool(fullscreenActive()),
      "core.os.render.window.set_input_exclusive": (_win, enabled) => bool(requestPointerLock(ny.int(enabled) !== 0)),
      "core.os.render.font_load_first": (paths, size = 0n) => {
        const count = ny.listLen(memoryRef, paths);
        for (let i = 0; i < count; i++) {
          const path = ny.text(memoryRef, ny.listGet(memoryRef, paths, ny.tag(i), 0n), 0);
          const font = assetFonts.get(path);
          if (!font) continue;
          const id = nextFontId++;
          assetFonts.set(id, { family: font.family, size: Math.max(1, ny.int(size)) });
          return ny.tag(id);
        }
        return ny.tag(0);
      },
      "core.os.render.window_should_close": () => bool(asyncifyRef.closed),
      "core.os.render.window.set_should_close": () => { asyncifyRef.closed = true; return 0n; },
      "core.os.render.window.close": () => { asyncifyRef.closed = true; return NY_TRUE; },
      ny_web_key_state: (code, edge) => {
        const key = Number(code);
        return (edge ? input.pressed.delete(key) : input.codes.has(key)) ? 1n : 0n;
      },
      "core.os.render.window.input.key_down": (key) => bool(input.codes.has(ny.int(key))),
      "core.os.render.window.input.key_pressed": (key) => {
        const code = ny.int(key);
        const pressed = input.pressed.has(code);
        if (pressed) input.pressed.delete(code);
        return bool(pressed);
      },
      "core.os.render.window.input.mouse_pos": () => list2f(input.mouse[0], input.mouse[1]),
      "core.os.render.window.input.mouse_button_down": (button = 0n) => bool(input.buttons.has(ny.int(button))),
      "core.os.render.window.input.mouse_button_pressed": (button = 0n) => {
        const code = ny.int(button);
        const pressed = input.pressedButtons.has(code);
        if (pressed) input.pressedButtons.delete(code);
        return bool(pressed);
      },
      "core.os.render.window.scroll_pos": () => list2f(input.scroll[0], input.scroll[1]),
      "core.os.render.window.input.touch_count": () => BigInt(input.touches.size),
      "core.os.render.window.input.touch_pos": (index = 0n) => {
        const i = ny.int(index);
        if (i < 0 || i >= input.touches.size) return list2f(0, 0);
        const pos = Array.from(input.touches.values())[i];
        return list2f(pos[0], pos[1]);
      },
      "core.os.render.window.input.touch_active": (index = 0n) => bool(ny.int(index) >= 0 && ny.int(index) < input.touches.size),
      "core.os.render.window.input.touch_id": (index = 0n) => {
        const i = ny.int(index);
        if (i < 0 || i >= input.touches.size) return -1n;
        return BigInt(Array.from(input.touches.keys())[i]);
      },
      "core.os.render.window.input.touch_cancelled": (id = 0n) => {
        const key = ny.int(id);
        const cancelled = input.touchCancels.has(key);
        if (cancelled) input.touchCancels.delete(key);
        return bool(cancelled);
      },
      "core.os.render.window.gamepad_count": () => ny.tag(readGamepads().length),
      "core.os.render.window.gamepad_connected": (pad = 0n) => bool(ny.int(pad) >= 0 && ny.int(pad) < readGamepads().length),
      "core.os.render.window.gamepad_name": (pad = 0n) => {
        const p = readGamepads()[ny.int(pad)];
        return p ? ny.string(memoryRef, String(p.id || "")) : ny.string(memoryRef, "");
      },
      "core.os.render.window.gamepad_guid": (pad = 0n) => {
        const p = readGamepads()[ny.int(pad)];
        return p ? ny.string(memoryRef, String(p.mapping || "standard")) : ny.string(memoryRef, "");
      },
      "core.os.render.window.gamepad_axis_count": (pad = 0n) => {
        const p = readGamepads()[ny.int(pad)];
        return p ? ny.tag((p.axes || []).length) : ny.tag(0);
      },
      "core.os.render.window.gamepad_button_count": (pad = 0n) => {
        const p = readGamepads()[ny.int(pad)];
        return p ? ny.tag((p.buttons || []).length) : ny.tag(0);
      },
      "core.os.render.window.gamepad_axis": (pad, axis) => {
        const p = readGamepads()[ny.int(pad)];
        const a = p ? (p.axes || [])[ny.int(axis)] : 0;
        return ny.fltFromNumber(memoryRef, Math.abs(a) < 1e-6 ? 0 : a);
      },
      "core.os.render.window.gamepad_button": (pad, button) => {
        const p = readGamepads()[ny.int(pad)];
        const b = p ? (p.buttons || [])[ny.int(button)] : null;
        return bool(b && !!b.pressed);
      },
      "core.os.render.window.test_report_touch": (count, x, y) => {
        canvas.dataset.touchCount = String(Number(BigInt.asIntN(64, BigInt(count || 0))));
        canvas.dataset.touchX = String(ny.numeric(memoryRef, x));
        canvas.dataset.touchY = String(ny.numeric(memoryRef, y));
        return NY_TRUE;
      },
      "core.os.render.window.test_report_gamepad": (count, buttonA, leftX) => {
        const pads = readGamepads();
        const padCount = pads.length;
        let mappedButtonA = 0;
        let mappedLeftX = 0;
        if (pads[0]) {
          const pressed = (pads[0].buttons || [])[0];
          mappedButtonA = pressed && !!pressed.pressed ? 1 : 0;
          mappedLeftX = Number((pads[0].axes || [])[0]) || 0;
        }
        canvas.setAttribute("data-gamepad-count", String(padCount));
        canvas.setAttribute("data-gamepad-buttonA", String(mappedButtonA));
        canvas.setAttribute("data-gamepad-leftX", String(mappedLeftX));
        return NY_TRUE;
      },
      "core.os.render.begin_frame_clear": (fill) => {
        frameTouched = true;
        setStageSize();
        ctx.fillStyle = color(fill, "rgba(0,0,0,1)");
        ctx.fillRect(0, 0, stage.width, stage.height);
        return NY_TRUE;
      },
      "core.os.render.framebuffer_size_f64": () => list2f(stage.width, stage.height),
      "core.os.render.get_framebuffer_size": () => list2i(stage.width, stage.height),
      "core.os.render.get_frame_time": () => webFrameDt,
      "core.os.render.set_ortho_2d": () => 0n,
      "core.os.render.viewer.graphics.geometry.matrix.mat4_identity": () => ny.tag(0),
      "core.os.ui.render.core.geometry.matrix.mat4_identity": () => ny.tag(0),
      "core.os.ui.render.geometry.matrix.mat4_identity": () => ny.tag(0),
      // Compatibility with already-built WebAssembly modules.
      "core.os.ui.render.matrix.mat4_identity": () => ny.tag(0),
      "core.os.render.camera_init": (position) => {
        if (webgl3d && ny.listLen(memoryRef, position) >= 3) {
          webgl3d.cameraPosition = [0, 1, 2].map((i) => ny.numeric(memoryRef, ny.listGet(memoryRef, position, ny.tag(i), 0n)));
        }
        return ny.tag(1);
      },
      "core.os.render.begin_mode_3d": (x = 0, y = 0, z = 4) => {
        if (webgl3d) {
          webgl3d.cameraPosition[0] = Number(x) || 0;
          webgl3d.cameraPosition[1] = Number(y) || 0;
          webgl3d.cameraPosition[2] = Number(z) || 0;
        }
        return bool(beginWebgl3d(memoryRef));
      },
      ny_web_3d_matrix_f32: (raw, model) => {
        if (!webgl3d) return NY_FALSE;
        const isModel = Number(model) !== 0;
        const p = ny.ptr(raw);
        if (!p) return NY_FALSE;
        const u8 = ny.u8(memoryRef);
        if (p + 64 > u8.byteLength) return NY_FALSE;
        const matrix = isModel ? webgl3d.model : webgl3d.vp;
        if (!isModel) {
          let changed = false;
          if ((p & 3) === 0) {
            const f32 = memoryRef._f32;
            const base = p >>> 2;
            for (let i = 0; i < 16; ++i) {
              if (matrix[i] !== f32[base + i]) { changed = true; break; }
            }
            if (!changed) return NY_TRUE;
            flushPendingWebMeshes(memoryRef);
            const f32b = memoryRef._f32;
            for (let i = 0; i < 16; ++i) matrix[i] = f32b[base + i];
          } else {
            const dv = memoryRef._dv;
            for (let i = 0; i < 16; ++i) {
              if (matrix[i] !== dv.getFloat32(p + i * 4, true)) { changed = true; break; }
            }
            if (!changed) return NY_TRUE;
            flushPendingWebMeshes(memoryRef);
            const dvb = memoryRef._dv;
            for (let i = 0; i < 16; ++i) matrix[i] = dvb.getFloat32(p + i * 4, true);
          }
          return NY_TRUE;
        }
        if ((p & 3) === 0) {
          const f32 = memoryRef._f32;
          const base = p >>> 2;
          for (let i = 0; i < 16; ++i) matrix[i] = f32[base + i];
        } else {
          const dv = memoryRef._dv;
          for (let i = 0; i < 16; ++i) matrix[i] = dv.getFloat32(p + i * 4, true);
        }
        return NY_TRUE;
      },
      ny_web_3d_flush_meshes: (bufPtr, count) => {
        if (!webgl3d || !webgl3d.active) return;
        const n = Number(count) >>> 0;
        const bp = Number(bufPtr) >>> 0;
        if (!n || !bp) return;
        ny.u8(memoryRef);
        const f32 = memoryRef._f32;
        const u32 = memoryRef._u32;
        const model = webgl3d.model;
        let base32 = bp >>> 2;
        for (let i = 0; i < n; i++, base32 += 22) {
          for (let k = 0; k < 16; k++) model[k] = f32[base32 + k];
          drawTriangles(
            memoryRef,
            u32[base32 + 16],
            u32[base32 + 17],
            3,
            u32[base32 + 18],
            u32[base32 + 19],
            u32[base32 + 20],
            u32[base32 + 21]
          );
        }
      },
      ny_web_3d_draw_mesh_f32: (matPtr, p, count, idx, n, flags, color) => {
        if (!webgl3d || !webgl3d.active) return NY_FALSE;
        flushPendingWebMeshes(memoryRef);
        const mp = ny.ptr(matPtr);
        if (mp) {
          const u8 = ny.u8(memoryRef);
          if (mp + 64 <= u8.byteLength) {
            const matrix = webgl3d.model;
            if ((mp & 3) === 0) {
              const f32 = memoryRef._f32;
              const base = mp >>> 2;
              for (let i = 0; i < 16; ++i) matrix[i] = f32[base + i];
            } else {
              const dv = memoryRef._dv;
              for (let i = 0; i < 16; ++i) matrix[i] = dv.getFloat32(mp + i * 4, true);
            }
          }
        }
        return bool(drawTriangles(memoryRef, p, count, 3, idx, n, Number(flags), Number(color)));
      },
      ny_web_3d_matrix: (values, model) => {
        if (!webgl3d) return NY_FALSE;
        flushPendingWebMeshes(memoryRef);
        const matrix = Number(model) ? webgl3d.model : webgl3d.vp;
        const p = ny.ptr(values);
        if (p > 32 && (p & 7) === 0) {
          const dv = ny.dv(memoryRef);
          const m32 = p <= dv.byteLength ? dv.getBigInt64(p - 32, true) : 0n;
          if (m32 === 0x4e59544255464d47n || m32 === 0x4e59544255465450n) {
            const len = Number(dv.getBigInt64(p - 24, true));
            const stride = Number(dv.getBigInt64(p - 16, true));
            const cap = Number(dv.getBigInt64(p - 8, true));
            if ((len === 16 || len === 18) && len <= cap && (stride === 8 || stride === 24) && p + len * stride <= dv.byteLength) {
              const off = len - 16;
              let fastOk = true;
              if (stride === 24) {
                const basePtr = p + off * 24;
                for (let i = 0; i < 16; ++i) {
                  const bp = basePtr + i * 24;
                  const tag = dv.getInt32(bp + 16, true);
                  const tagHi = dv.getInt32(bp + 20, true);
                  if (tagHi === 0 && tag === 110) {
                    const rawLo = dv.getInt32(bp, true);
                    const rawHi = dv.getInt32(bp + 4, true);
                    if (rawHi === 0 && rawLo > 8 && rawLo < dv.byteLength && (rawLo & 7) === 0 &&
                        ny.isManagedObject(memoryRef, rawLo) && dv.getInt32(rawLo - 8, true) === 110) {
                      matrix[i] = dv.getFloat64(rawLo, true);
                    } else {
                      matrix[i] = dv.getFloat64(bp, true);
                    }
                  } else if (tagHi === 0 && (tag === 1 || tag === 3)) {
                    matrix[i] = Number(dv.getBigInt64(bp, true));
                  } else {
                    fastOk = false;
                    break;
                  }
                }
              } else {
                const basePtr = p + off * 8;
                for (let i = 0; i < 16; ++i) {
                  const bp = basePtr + i * 8;
                  const lo = dv.getInt32(bp, true);
                  const hi = dv.getInt32(bp + 4, true);
                  if (hi === 0 && (lo & 1) === 0 && lo >= 4096 && lo < dv.byteLength &&
                      ny.isManagedObject(memoryRef, lo) && dv.getInt32(lo - 8, true) === 110) {
                    matrix[i] = dv.getFloat64(lo, true);
                  } else if (hi === 0 && (lo & 1) === 0 && lo >= 4096) {
                    fastOk = false;
                    break;
                  } else {
                    matrix[i] = hi === 0 ? (lo >>> 0) : Number(dv.getBigInt64(bp, true));
                  }
                }
              }
              if (fastOk) return NY_TRUE;
            }
          }
        }
        const table = ny.getTbuf(memoryRef, p);
        if (table) {
          const len = ny.tbufSyncCount(memoryRef, table);
          if (len !== 16 && len !== 18) return NY_FALSE;
          const off = len - 16;
          if (memoryRef.readTyped) {
            for (let i = 0; i < 16; ++i) {
              const v = memoryRef.readTyped(table, off + i);
              matrix[i] = Number(ny.numeric(memoryRef, v === null ? 0n : v));
            }
            return NY_TRUE;
          }
        }
        const len = ny.listLen(memoryRef, values);
        if (len !== 16 && len !== 18) return NY_FALSE;
        for (let i=0;i<16;++i)
          matrix[i] = ny.numeric(memoryRef,ny.listGet(memoryRef,values,ny.tag(i+len-16),0n));
        return NY_TRUE;
      },
      ny_web_3d_vertices: (p, count, mode) => {
        flushPendingWebMeshes(memoryRef);
        return bool(drawTriangles(memoryRef,p,count,Number(mode)));
      },
      ny_web_3d_liquid: (level, time, density, caustics) => {
        if (!webgl3d?.active) return NY_FALSE;
        flushPendingWebMeshes(memoryRef);
        webgl3d.liquid[0] = level; webgl3d.liquid[1] = time;
        webgl3d.liquid[2] = density; webgl3d.liquid[3] = caustics;
        return NY_TRUE;
      },
      ny_web_3d_sun: (azimuth,elevation,diameter,energy) => {
        if (!webgl3d) return NY_FALSE;
        flushPendingWebMeshes(memoryRef);
        const a = azimuth*Math.PI/180, e = elevation*Math.PI/180;
        webgl3d.sunlight[0] = Math.sin(a)*Math.cos(e);
        webgl3d.sunlight[1] = Math.sin(e);
        webgl3d.sunlight[2] = Math.cos(a)*Math.cos(e);
        webgl3d.sunlight[3] = energy;
        webgl3d.diameter = diameter;
        return NY_TRUE;
      },
      ny_web_3d_mesh: (p,count,idx,n,flags,color) => {
        flushPendingWebMeshes(memoryRef);
        return bool(drawTriangles(memoryRef,p,count,3,idx,n,Number(flags),Number(color)));
      },
      "core.os.render.end_mode_3d": () => { endWebgl3d(memoryRef); return NY_TRUE; },
      ny_web_set_clear_color: (r, g, b, a) => {
        if (!webgl3d) return NY_FALSE;
        webgl3d.clearColor = [
          Math.max(0, Math.min(1, Number(r) || 0)),
          Math.max(0, Math.min(1, Number(g) || 0)),
          Math.max(0, Math.min(1, Number(b) || 0)),
          Number.isFinite(Number(a)) ? Math.max(0, Math.min(1, Number(a))) : 1,
        ];
        return NY_TRUE;
      },
      "core.os.render.draw_cube": (x, y, z, size, r, g, b, a) => {
        const channels = [Number(r) || 0, Number(g) || 0, Number(b) || 0, Number.isFinite(Number(a)) ? Number(a) : 1]
          .map((v) => Math.max(0, Math.min(1, v)));
        return bool(drawCube(Number(x) || 0, Number(y) || 0, Number(z) || 0, Number(size) || 1, channels));
      },
      "core.os.render.draw_rect": (x, y, w, h, fill) => {
        frameTouched = true;
        ctx.fillStyle = color(fill, "rgba(255,255,255,1)");
        ctx.fillRect(x, y, w, h);
        return 0n;
      },
      "core.os.render.draw_circle": (x, y, radius, fill) => {
        frameTouched = true;
        ctx.fillStyle = color(fill, "rgba(255,255,255,1)");
        ctx.beginPath();
        ctx.arc(x, y, radius, 0, Math.PI * 2);
        ctx.fill();
        return 0n;
      },
      "core.os.render.draw_text": (fontId, text, x, y, fill) => {
        frameTouched = true;
        ctx.fillStyle = color(fill, "rgba(255,255,255,1)");
        const font = assetFonts.get(ny.int(fontId));
        const size = font ? Math.max(1, Math.round(font.size)) : 35;
        ctx.font = font ? `${size}px "${font.family}", monospace` : "35px 'Nytrix Monocraft', ui-monospace, monospace";
        ctx.textBaseline = "top";
        ctx.fillText(ny.text(memoryRef, text, 0), Math.round(x), Math.round(y));
        return 0n;
      },
      "core.os.render.measure_text": (fontId, text) => {
        const font = assetFonts.get(ny.int(fontId));
        const size = font ? Math.max(1, Math.round(font.size)) : 35;
        ctx.font = font ? `${size}px "${font.family}", monospace` : "35px 'Nytrix Monocraft', ui-monospace, monospace";
        const metrics = ctx.measureText(ny.text(memoryRef, text, 0));
        const ascent = Number(metrics.actualBoundingBoxAscent || size * 0.8);
        const descent = Number(metrics.actualBoundingBoxDescent || size * 0.2);
        return list2f(Number(metrics.width), ascent + descent);
      },
      "core.os.render.draw_text_centered": (fontId, text, cx, cy, fill) => {
        frameTouched = true;
        ctx.fillStyle = color(fill, "rgba(255,255,255,1)");
        const font = assetFonts.get(ny.int(fontId));
        const size = font ? Math.max(1, Math.round(font.size)) : 35;
        ctx.font = font ? `${size}px "${font.family}", monospace` : "35px 'Nytrix Monocraft', ui-monospace, monospace";
        ctx.textAlign = "center";
        ctx.textBaseline = "middle";
        ctx.fillText(ny.text(memoryRef, text, 0), Math.round(cx), Math.round(cy));
        ctx.textAlign = "start";
        ctx.textBaseline = "top";
        return 0n;
      },
      "core.os.render.texture_create_rgba": (w, h, pixels, format, filter, wrap_s, wrap_t, use_mipmaps) => {
        const width = ny.int(w);
        const height = ny.int(h);
        const total = width * height * 4;
        const isList = pixels !== 0n && ny.listLen(memoryRef, pixels) >= total;
        if (width <= 0 || height <= 0 || (!isList && !pixels)) return ny.tag(-1);
        const byte = (i) => {
          if (isList) {
            const raw = ny.listGet(memoryRef, pixels, ny.tag(i), 0n);
            return typeof raw === "bigint" ? Number(raw) & 255 : (Number(raw) || 0) & 255;
          }
          return ny.u8(memoryRef)[ny.ptr(pixels) + i] || 0;
        };
        const rgba8 = new Uint8ClampedArray(total);
        for (let i = 0; i < total; i++) rgba8[i] = byte(i);
        const cvs = document.createElement("canvas");
        cvs.width = width;
        cvs.height = height;
        const cctx = cvs.getContext("2d");
        cctx.putImageData(new ImageData(new Uint8ClampedArray(rgba8), width, height), 0, 0);
        const id = nextTextureId++;
        g2dTextures.set(id, { canvas: cvs, w: width, h: height, filter });
        return ny.tag(id);
      },
      "core.os.render.texture_size": (tex) => {
        const t = g2dTextures.get(ny.int(tex));
        return list2i(t ? t.w : 0, t ? t.h : 0);
      },
      "core.os.render.texture_destroy": (tex) => {
        g2dTextures.delete(ny.int(tex));
        return NY_TRUE;
      },
      "core.os.render.draw_texture": (texId, x, y, scale, fill) => {
        const t = g2dTextures.get(ny.int(texId));
        if (!t) return 0n;
        frameTouched = true;
        ctx.imageSmoothingEnabled = false;
        ctx.drawImage(t.canvas,
          Math.round(x),
          Math.round(y),
          t.w * Math.max(0.001, scale),
          t.h * Math.max(0.001, scale));
        return 0n;
      },
      "core.os.render.get_pixel": (x, y) => {
        const data = ctx.getImageData(Math.round(Number(x)), Math.round(Number(y)), 1, 1).data;
        return list4f(data[0] / 255, data[1] / 255, data[2] / 255, data[3] / 255);
      },
      "core.os.render.end_frame": () => {
        const controller = asyncifyRef.controller;
        if (controller?.rewinding()) controller.finishRewind();
        else {
          framePresented = true;
          present();
          controller?.yieldFrame();
        }
        return NY_TRUE;
      },
    };
    // Keep host imports for previously compiled renderer and window modules.
    for (const [name, handler] of Object.entries(imports)) {
      if (name.startsWith("core.os.render.")) {
        imports[name.replace("core.os.render.", "core.os.ui.render.")] = handler;
      }
      if (name.startsWith("core.os.render.window.")) {
        imports[name.replace("core.os.render.window.", "core.os.ui.window.")] = handler;
      }
    }
    return imports;
  }

  function makeAsyncify(instance, memoryRef, entry) {
    const state = () => Number(instance.exports.asyncify_get_state());
    const memory = memoryRef.memory;
    const reserve = 8 * 1024 * 1024;
    const header = 16;
    const data = memory.buffer.byteLength;
    memory.grow(Math.ceil((reserve + header) / 65536));
    memoryRef.asyncifyStart = data;
    memoryRef.asyncifyEnd = data + reserve + header;
    const view = new DataView(memory.buffer);
    view.setUint32(data, data + header, true);
    view.setUint32(data + 4, data + reserve + header, true);
    view.setUint32(data + 8, 1, true);
    let pending = false;
    let resumeAt = 0;
    let resumeValue = 0n;
    let resumeReady = false;
    let resumeWake = null;
    const notifyResume = () => {
      resumeAt = 0;
      resumeReady = true;
      const wake = resumeWake;
      resumeWake = null;
      if (wake) wake(performance.now());
    };
    return {
      yieldFrame() {
        if (state() !== 0 || pending) return;
        pending = true;
        resumeAt = 0;
        instance.exports.asyncify_start_unwind(data);
      },
      sleep(ms) {
        if (state() === 2) {
          instance.exports.asyncify_stop_rewind();
          return;
        }
        if (state() !== 0 || pending) return;
        pending = true;
        resumeAt = performance.now() + Math.max(0, Number(ms) || 0);
        instance.exports.asyncify_start_unwind(data);
      },
      fetch(load) {
        if (state() === 2) {
          instance.exports.asyncify_stop_rewind();
          const value = resumeValue;
          resumeValue = 0n;
          return value;
        }
        if (state() !== 0 || pending) return 0n;
        pending = true;
        resumeAt = Infinity;
        resumeReady = false;
        Promise.resolve().then(load).then((value) => {
          resumeValue = value == null ? 0n : value;
          notifyResume();
        }, () => {
          resumeValue = 0n;
          notifyResume();
        });
        instance.exports.asyncify_start_unwind(data);
        return 0n;
      },
      resume(dt) {
        webFrameDt = Math.max(1 / 240, Math.min(1 / 20, dt || (1 / 60)));
        pending = false;
        resumeAt = 0;
        instance.exports.asyncify_start_rewind(data);
        try {
          entry();
        } finally {
          if (state() === 2) instance.exports.asyncify_stop_rewind();
        }
      },
      needsResume() { return state() === 1; },
      resumeDelay() { return Math.max(0, resumeAt - performance.now()); },
      waitForResume(wake) {
        if (resumeReady) wake(performance.now());
        else resumeWake = wake;
      },
      rewinding() { return state() === 2; },
      finishUnwind() { if (state() === 1) instance.exports.asyncify_stop_unwind(); },
      finishRewind() { if (state() === 2) instance.exports.asyncify_stop_rewind(); },
    };
  }

  function makeRuntimeImports(meta, memoryRef, asyncifyRef) {
    // Only explicit raw allocations participate in recycling. Scope both
    // maps to the instance so reloading cannot alias an earlier game's heap.
    const rawSizes = new Map();
    const freeBlocks = new Map();
    function allocateRaw(n) {
      if (!Number.isSafeInteger(n) || n < 0 || n > 0xffffffff) return 0n;
      const capacity = Math.ceil(Math.max(1, n) / 16) * 16;
      const p = freeBlocks.get(capacity)?.pop() || ny.alloc(memoryRef, capacity + 16) + 16;
      ny.u8(memoryRef).fill(0, p - 16, p + capacity);
      rawSizes.set(p, { n, capacity });
      return BigInt(p);
    }
    function freeRaw(pointer) {
      const p = ny.ptr(pointer);
      const block = rawSizes.get(p);
      if (block) {
        rawSizes.delete(p);
        ny.unmarkObject(memoryRef, p);
        if (!freeBlocks.has(block.capacity)) freeBlocks.set(block.capacity, []);
        freeBlocks.get(block.capacity).push(p);
      }
      return 0n;
    }
    function resizeRaw(pointer, n) {
      const old = ny.ptr(pointer);
      const next = allocateRaw(n);
      if (next) memoryRef.reallocCount = (memoryRef.reallocCount || 0) + 1;
      if (next && rawSizes.has(old)) {
        const length = Math.min(rawSizes.get(old).n, n);
        ny.u8(memoryRef).copyWithin(Number(next), old, old + length);
        freeRaw(pointer);
      }
      return next;
    }
    const virtualFiles = new Map();
    const webSockets = new Map();
    const mutexes = new Set();
    let nextMutex = 0x70000000;
    let nextWebSocket = 1;
    const persistedPrefix = "nytrix.vfs.";
    const persistedDirPrefix = "nytrix.vfs.dir.";
    let nextVirtualFd = 0x10000;
    const orderedValue = v => ny.isFloat(memoryRef, v) ? ny.flt(memoryRef, v) : runtimeAnyToI64(v);
    const runtimeAnyToI64 = (value) => {
      if (typeof value === "number") return BigInt(Math.trunc(value));
      if (typeof value !== "bigint") return 0n;
      const v = BigInt.asIntN(64, value);
      if ((v & 1n) === 1n) return v >> 1n;
      if (v === NY_TRUE) return 1n;
      if (v === NY_FALSE) return 0n;
      if (v === 0n) return 0n;
      const tag = ny.tagof(memoryRef, v);
      if (tag === 110n) return BigInt(Math.trunc(ny.flt(memoryRef, v)));
      return v;
    };
    const staticCStrToManaged = new Map();
    const staticCStrToJs = new Map();
    const runtimeCString = (value) => {
      const p = ny.ptr(value);
      if (p <= 0) return "";
      const heapStart = memoryRef.heapStart || 0;
      if (p < heapStart) {
        const cached = staticCStrToJs.get(p);
        if (cached !== undefined) return cached;
      }
      const bytes = ny.u8(memoryRef);
      let end = p;
      while (end < bytes.length && bytes[end] !== 0) end++;
      const s = dec.decode(bytes.subarray(p, end));
      if (p < heapStart && !ny.isManagedObject(memoryRef, p) &&
          !(globalThis.__nyWebTbufs && globalThis.__nyWebTbufs[p])) {
        staticCStrToJs.set(p, s);
      }
      return s;
    };
    const runtimeText = (value) => {
      const tag = ny.tagof(memoryRef, value);
      return tag === 120n || tag === 121n
        ? ny.text(memoryRef, value, 0)
        : runtimeCString(value);
    };
    const webDictKey = (key) => {
      if (typeof key !== "bigint") return runtimeCString(key);
      if ((key & 1n) === 1n) return key >> 1n;
      const p = Number(key);
      if (p > 0) {
        if (p < (memoryRef.heapStart || 0)) {
          const cached = staticCStrToJs.get(p);
          if (cached !== undefined) return cached;
        } else if (memoryRef._internedStrings) {
          const cached = memoryRef._internedStrings.get(p);
          if (cached !== undefined) return cached;
        }
      }
      const tag = ny.tagof(memoryRef, key);
      if (tag === 120n || tag === 121n) return ny.text(memoryRef, key, 0);
      return runtimeCString(key);
    };
    const boxScalarWord = (raw, zeroIsNil) => {
      const v = typeof raw === "bigint" ? raw : BigInt(raw || 0);
      if (v === 0n) return zeroIsNil ? 0n : 1n;
      if (v > 0n && v < 4096n) return (v << 1n) | 1n;
      if (v < 0n && v > -4096n) return (v << 1n) | 1n;
      const i = (v >= -0x8000000000000000n && v <= 0x7fffffffffffffffn) ? v : BigInt.asIntN(64, v);
      if (i === 0n) return zeroIsNil ? 0n : 1n;
      if (ny.isFnValue(i)) return i;
      if (i > 0n && (i & 1n) === 0n && i < 0x100000000n) {
        const p = Number(i);
        if (ny.tbufTag(memoryRef, p) || globalThis.__nyWebDicts[p]) return i;
        if (ny.tagof(memoryRef, i) !== 0n) return i;
      }
      return BigInt.asIntN(64, (i << 1n) | 1n);
    };
    const tbufBoxWord = (raw) => boxScalarWord(raw, true);
    const tbufReadRawValue = (entry, at) => {
      if (!entry || at < 0 || at >= ny.tbufSyncCount(memoryRef, entry)) return null;
      const stride = entry.stride || 8;
      if (stride >= 24) {
        if (at < (entry.memCapacity || 0)) {
          const base = entry.ptr + at * stride;
          const value = ny.readI64(memoryRef, base);
          const tag = ny.readI64(memoryRef, base + 16);
          if (tag === 110n) return ny.tagof(memoryRef, value) === 110n ? value : ny.fltBox(memoryRef, value);
          if (tag === 120n || tag === 121n) { const vt = ny.tagof(memoryRef, value); return (vt === 120n || vt === 121n) ? value : ny.string(memoryRef, runtimeCString(value)); }
          return value;
        }
        if (at < entry.values.length) {
          const raw = BigInt(entry.values[at] || 0n);
          return (raw & 1n) === 1n ? raw >> 1n : raw;
        }
        return null;
      }
      if (at < (entry.memCapacity || 0)) return ny.readI64(memoryRef, entry.ptr + at * stride);
      if (at < entry.values.length) return BigInt.asIntN(64, BigInt(entry.values[at] || 0n));
      return null;
    };
    const tbufReadValue = (entry, at) => {
      if (!entry || at < 0) return null;
      const count = ny.tbufSyncCount(memoryRef, entry);
      if (at >= count) return null;
      const stride = entry.stride || 8;
      if (stride >= 24) {
        if (at < (entry.memCapacity || 0)) {
          const base = entry.ptr + at * stride;
          const dv = ny.dv(memoryRef);
          const tag = dv.getInt32(base + 16, true);
          const tagHi = dv.getInt32(base + 20, true);
          const value = dv.getBigInt64(base, true);
          if (tagHi === 0) {
            if (tag === 1 || tag === 3) {
              return value === 0n ? 1n : BigInt.asIntN(64, (value << 1n) | 1n);
            }
            if (tag === 0) return boxScalarWord(value, true);
            if (tag === 110) return (value & 1n) === 0n && ny.tagof(memoryRef, value) === 110n ? value : ny.fltBox(memoryRef, value);
            if (tag === 120 || tag === 121) { const vt = (value & 1n) === 0n ? ny.tagof(memoryRef, value) : 0n; return (vt === 120n || vt === 121n) ? value : ny.string(memoryRef, runtimeCString(value)); }
          }
          return value;
        }
        if (at < entry.values.length) return BigInt(entry.values[at] || 0n);
        return null;
      }
      if (at < (entry.memCapacity || 0)) return boxScalarWord(ny.readI64(memoryRef, entry.ptr + at * stride), false);
      if (at < entry.values.length) return boxScalarWord(entry.values[at] || 0n, false);
      return null;
    };
    memoryRef.readTyped = tbufReadValue;
    const tbufWriteValue = (p, entry, at, value, alreadyRaw = false) => {
      if (!entry || at < 0) return;
      if (memoryRef._gcWarmupHeap && memoryRef._gcRemTbuf) {
        const vp = typeof value === "bigint" ? Number(value) : Number(value || 0);
        if (vp >= memoryRef._gcWarmupHeap && (vp & 7) === 0) memoryRef._gcRemTbuf(p);
      } else {
        ny.pinYoung(memoryRef, value);
      }
      const stride = entry.stride || 8;
      if (stride >= 24) {
        entry.values[at] = value;
        if (at < (entry.memCapacity || 0)) {
          const base = p + at * stride;
          // A descriptor stores the integer payload and its type separately.
          // Writing a tagged integer here boxes it twice on the next read.
          const integer = !alreadyRaw && (value & 1n) !== 0n;
          const tag = integer ? 3n : ny.tagof(memoryRef, value);
          const dv = ny.dv(memoryRef);
          dv.setBigInt64(base, integer ? value >> 1n : value, true);
          dv.setBigInt64(base + 8, 0n, true);
          dv.setBigInt64(base + 16, tag, true);
        }
        return;
      }
      let stored = BigInt.asIntN(64, BigInt(value || 0));
      if (!alreadyRaw && (stored & 1n) === 1n) stored >>= 1n;
      entry.values[at] = stored;
      if (at < (entry.memCapacity || 0)) ny.writeI64(memoryRef, p + at * stride, stored);
    };
    const webListLen = (lst) => {
      const table = ny.getTbuf(memoryRef, ny.ptr(lst));
      if (table) return ny.tbufSyncCount(memoryRef, table);
      return ny.listLen(memoryRef, lst);
    };
    const webListGet = (lst, idx, fallback = 0n) => {
      const table = ny.getTbuf(memoryRef, ny.ptr(lst));
      if (table) {
        const at = ny.int(idx);
        const found = tbufReadValue(table, at);
        return found === null ? fallback : found;
      }
      return ny.listGet(memoryRef, lst, idx, fallback);
    };
    const webListGetRaw = (lst, idx, fallback = 0n) => {
      const p = ny.ptr(lst);
      const table = ny.getTbuf(memoryRef, p);
      if (!table) return webListGet(lst, idx, fallback);
      const count = ny.tbufSyncCount(memoryRef, table);
      let i = Number(BigInt.asIntN(64, BigInt(idx || 0)));
      if (i < 0) i += count;
      if (i < 0 || i >= count) return fallback;
      const stride = table.stride || 8;
      if (stride >= 24) {
        if (i < (table.memCapacity || 0)) {
          const base = table.ptr + i * stride;
          const value = ny.readI64(memoryRef, base);
          const tag = ny.readI64(memoryRef, base + 16);
          if (tag === 110n) return ny.tagof(memoryRef, value) === 110n ? value : ny.fltBox(memoryRef, value);
          if (tag === 120n || tag === 121n) { const vt = ny.tagof(memoryRef, value); return (vt === 120n || vt === 121n) ? value : ny.string(memoryRef, runtimeCString(value)); }
          return value;
        }
        return BigInt(table.values[i] || 0n);
      }
      if (i < (table.memCapacity || 0)) return ny.readI64(memoryRef, table.ptr + i * stride);
      return BigInt(table.values[i] || 0n);
    };
    const webListSet = (lst, idx, value) => {
      const p = ny.ptr(lst);
      const table = ny.getTbuf(memoryRef, p);
      if (table) {
        const count = ny.tbufSyncCount(memoryRef, table);
        const at = ny.int(idx);
        if (at >= 0 && at < (table.capacity || count)) {
          tbufWriteValue(table.ptr, table, at, value);
          table.count = Math.max(count, at + 1);
          ny.tbufWriteCount(memoryRef, table);
        }
        return value;
      }
      return ny.listSet(memoryRef, lst, idx, value);
    };
    const webListSetLen = (lst, n) => {
      const table = ny.getTbuf(memoryRef, ny.ptr(lst));
      if (table) {
        const count = Math.max(0, ny.int(n));
        table.count = count;
        while (table.values.length < count) table.values.push(0n);
        ny.tbufWriteCount(memoryRef, table);
        return ny.tag(count);
      }
      return ny.listSetLen(memoryRef, lst, n);
    };
    const ensureTbufCapacity = (buffer, table, needed) => {
      if (needed <= (table.memCapacity || 0)) return BigInt(table.ptr);
      const stride = table.stride || 8;
      const oldPtr = table.ptr;
      const oldCap = table.memCapacity || 0;
      const newCap = Math.max(needed, oldCap * 2, 16);
      const newPtr = ny.alloc(memoryRef, Math.max(32, newCap * stride) + 32) + 32;
      const bytes = ny.u8(memoryRef);
      if (oldCap > 0) bytes.copyWithin(newPtr, oldPtr, oldPtr + Math.min(oldCap, newCap) * stride);
      if (newCap > oldCap) bytes.fill(0, newPtr + oldCap * stride, newPtr + newCap * stride);
      // Invalidate old buffer's magic header so Wasm runtime redirects stale pointers through JS.
      if (oldPtr >= 32) ny.dv(memoryRef).setBigInt64(oldPtr - 32, 0n, true);
      table.ptr = newPtr;
      table.capacity = newCap;
      table.memCapacity = newCap;
      table.hasHeader = true;
      ny.tbufWriteHeader(memoryRef, table);
      if (memoryRef._gcWarmupHeap && memoryRef._gcRemTbuf) memoryRef._gcRemTbuf(newPtr);
      globalThis.__nyWebTbufs[newPtr] = table;
      return BigInt(newPtr);
    };
    const webListAppend = (lst, val) => {
      const p = ny.ptr(lst);
      const table = ny.getTbuf(memoryRef, p);
      if (table) {
        const at = ny.tbufSyncCount(memoryRef, table);
        table.count = at + 1;
        const out = ensureTbufCapacity(lst, table, table.count);
        ny.tbufWriteCount(memoryRef, table);
        tbufWriteValue(ny.ptr(out), table, at, val);
        return out;
      }
      return ny.listAppend(memoryRef, lst, val);
    };
    const newWebTbufFromValues = (values, stride = 8) => {
      const count = values.length;
      const entry = ny.tbufAlloc(memoryRef, count, Math.max(8, count), stride, values.slice());
      for (let i = 0; i < count; i++) tbufWriteValue(entry.ptr, entry, i, values[i]);
      return BigInt(entry.ptr);
    };
    const webDictKeyWord = (key) => {
      if (typeof key === "string") return ny.string(memoryRef, key);
      return BigInt.asIntN(64, (BigInt(key) << 1n) | 1n);
    };
    const registerWebTbuf = (buffer) => {
      const p = ny.ptr(buffer);
      if (p <= 32 || globalThis.__nyWebTbufs[p]) return;
      try {
        const view = ny.dv(memoryRef);
        if (view.getBigInt64(p - 32, true) !== 0x4e59544255464d47n) return;
        const count = Number(view.getBigInt64(p - 24, true));
        const stride = Number(view.getBigInt64(p - 16, true));
        const capacity = Number(view.getBigInt64(p - 8, true));
        const values = [];
        for (let i = 0; i < count; i++) values.push(view.getBigInt64(p + i * stride, true));
        globalThis.__nyWebTbufs[p] = { ptr: p, count, capacity, stride, memCapacity: count, values, isStatic: true, hasHeader: true };
      } catch (_) {}
    };
    const bigintObjects = new Map();
    const bigintDecode = (value) => {
      const v = BigInt.asIntN(64, BigInt(value || 0));
      if ((v & 1n) === 1n) return v >> 1n;
      const stored = bigintObjects.get(Number(v));
      return stored === undefined ? 0n : stored;
    };
    const bigintEncode = (value) => {
      const v = BigInt(value);
      const base = ny.alloc(memoryRef, 32);
      const ptr = base + 8;
      ny.writeI64(memoryRef, ptr - 8, 130n);
      ny.writeI64(memoryRef, ptr, ny.tag(0));
      bigintObjects.set(ptr, v);
      ny.markObject(memoryRef, ptr);
      return BigInt(ptr);
    };
    const runtimeAnyToCstr = (value) => {
      const tag = ny.tagof(memoryRef, value);
      if (tag === 120n || tag === 121n) return BigInt(value);
      const bytes = enc.encode(ny.valueToString(memoryRef, value) + "\0");
      const p = ny.alloc(memoryRef, bytes.length);
      ny.u8(memoryRef).set(bytes, p);
      return BigInt(p);
    };
    const runtimeCStringPtr = (text) => {
      const bytes = enc.encode(String(text) + "\0");
      const p = ny.alloc(memoryRef, bytes.length);
      ny.u8(memoryRef).set(bytes, p);
      return BigInt(p);
    };
    const looksLikeCString = (value) => {
      const x = BigInt.asIntN(64, BigInt(value || 0));
      if (x <= 4096n || (x & 1n) === 1n) return false;
      const p = Number(x);
      if (globalThis.__nyWebTbufs && globalThis.__nyWebTbufs[p]) return false;
      if (globalThis.__nyWebDicts && globalThis.__nyWebDicts[p]) return false;
      const bytes = ny.u8(memoryRef);
      if (p >= bytes.length) return false;
      const tag = ny.tagof(memoryRef, x);
      if (tag === 110n || tag === 100n || tag === 101n || tag === 130n) return false;
      const limit = Math.min(bytes.length, p + 4096);
      for (let i = p; i < limit; i++) {
        const b = bytes[i];
        if (b === 0) return i > p;
        if (b < 0x09 || (b > 0x0d && b < 0x20)) return false;
      }
      return false;
    };
    // Lists print recursively (nested lists printed as "[list N]").
    globalThis.__nyTbufText = (buffer, depth = 0) => {
      const table = globalThis.__nyWebTbufs[ny.ptr(buffer)];
      if (!table) return "";
      if (depth > 8) return "[...]";
      const items = [];
      const count = ny.tbufSyncCount(memoryRef, table);
      for (let i = 0; i < count; i++) {
        const v = tbufReadValue(table, i);
        if (v === null) { items.push("0"); continue; }
        const tag = ny.tagof(memoryRef, v);
        if (tag === 120n || tag === 121n) items.push('"' + ny.text(memoryRef, v, 0) + '"');
        else if (tag === 100n || tag === 103n) items.push(globalThis.__nyTbufText(v, depth + 1));
        else items.push(ny.valueToString(memoryRef, v));
      }
      return (table.isTuple ? "(" : "[") + items.join(", ") + (table.isTuple ? ")" : "]");
    };
    const containsRaw = (container, item) => {
      const table = globalThis.__nyWebDicts[ny.ptr(container)];
      if (table) return ny.bool(table.has(webDictKey(item)));
      const tag = ny.tagof(memoryRef, container);
      if (tag === 120n || tag === 121n)
        return ny.bool(ny.text(memoryRef, container, 0).includes(ny.valueToString(memoryRef, item)));
      const tbuf = globalThis.__nyWebTbufs[ny.ptr(container)];
      if (tbuf) {
        const count = ny.tbufSyncCount(memoryRef, tbuf);
        for (let i = 0; i < count; i++) {
          const v = tbufReadValue(tbuf, i);
          if (v !== null && ny.equal(memoryRef, v, item)) return NY_TRUE;
        }
      }
      return NY_FALSE;
    };
    const rawLen = (value) => {
      const p = ny.ptr(value);
      if (globalThis.__nyWebDicts[p]) return BigInt(globalThis.__nyWebDicts[p].size);
      const tag = ny.tagof(memoryRef, value);
      if (tag === 100n || tag === 103n) { const table = ny.getTbuf(memoryRef, p); return BigInt(table ? ny.tbufSyncCount(memoryRef, table) : ny.listLen(memoryRef, value)); }
      if (tag === 120n || tag === 121n || tag === 122n) {
        const hdr = ny.readI64(memoryRef, p - 16);
        return (hdr & 1n) === 1n ? hdr >> 1n : hdr;
      }
      return 0n;
    };
    const runtimeCstrLen = (value) => {
      const tag = ny.tagof(memoryRef, value);
      if (tag === 120n || tag === 121n || tag === 122n) {
        const p = ny.ptr(value);
        const hdr = ny.readI64(memoryRef, p - 16);
        return (hdr & 1n) === 1n ? hdr >> 1n : hdr;
      }
      const p = ny.ptr(value);
      if (p <= 0) return 0n;
      const bytes = ny.u8(memoryRef);
      let end = p;
      while (end < bytes.length && bytes[end] !== 0) end++;
      return BigInt(end - p);
    };
    const assetPath = (value) => {
      // The browser VFS has one root, the repo: "/etc/x" (a repo path
      // resolved against an empty cwd), "./etc/x" and "etc/x" are one file.
      const path = String(value || "").replaceAll("\\", "/");
      return path.replace(/^(?:\.\/|\/)+/, "");
    };
    const assetBytes = (value) => {
      const path = assetPath(value);
      return assetCache.get(path) || assetCache.get(path.split("/").pop());
    };
    const base64Bytes = (text) => {
      try {
        const raw = atob(text);
        const bytes = new Uint8Array(raw.length);
        for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
        return bytes;
      } catch (_) { return null; }
    };
    const ephemeralVfs = new Map();
    const isEphemeralCachePath = (path) => path.startsWith("build/cache/") || path.startsWith("cache/");
    const storedBytes = (path) => {
      if (ephemeralVfs.has(path)) return ephemeralVfs.get(path);
      try {
        if (!window.localStorage) return null;
        const value = window.localStorage.getItem(persistedPrefix + path);
        return value == null ? null : base64Bytes(value);
      } catch (_) { return null; }
    };
    const persistBytes = (path, bytes) => {
      if (isEphemeralCachePath(path) || bytes.length > 262144) {
        ephemeralVfs.set(path, new Uint8Array(bytes));
        return true;
      }
      try {
        if (!window.localStorage) return false;
        let binary = "";
        for (let i = 0; i < bytes.length; i += 0x8000) {
          binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
        }
        window.localStorage.setItem(persistedPrefix + path, btoa(binary));
        return true;
      } catch (_) {
        ephemeralVfs.set(path, new Uint8Array(bytes));
        return false;
      }
    };
    const removePersisted = (path) => {
      try {
        if (!window.localStorage) return false;
        window.localStorage.removeItem(persistedPrefix + path);
        return true;
      } catch (_) { return false; }
    };
    const storedDir = (path) => {
      try {
        return !!window.localStorage && window.localStorage.getItem(persistedDirPrefix + path) === "1";
      } catch (_) { return false; }
    };
    const persistDir = (path) => {
      try {
        if (!window.localStorage) return false;
        window.localStorage.setItem(persistedDirPrefix + path, "1");
        return true;
      } catch (_) { return false; }
    };
    const removePersistedDir = (path) => {
      try {
        if (!window.localStorage) return false;
        window.localStorage.removeItem(persistedDirPrefix + path);
        return true;
      } catch (_) { return false; }
    };
    const virtualBytes = (path) => storedBytes(path) || assetBytes(path) || null;
    const virtualPath = (value) => assetPath(ny.text(memoryRef, value, 0));
    const virtualDirectory = (path) => {
      const prefix = path && path !== "." ? path.replace(/\/$/, "") + "/" : "";
      const names = new Set();
      const add = (candidate) => {
        const p = assetPath(candidate);
        if (!p.startsWith(prefix)) return;
        const rest = p.slice(prefix.length);
        if (!rest) return;
        names.add(rest.split("/", 1)[0]);
      };
      for (const p of assetCache.keys()) add(p);
      for (const p of virtualFiles.values()) add(p.path);
      try {
        if (window.localStorage) {
          for (let i = 0; i < window.localStorage.length; i++) {
            const key = window.localStorage.key(i) || "";
            if (key.startsWith(persistedPrefix) && !key.startsWith(persistedDirPrefix))
              add(key.slice(persistedPrefix.length));
            else if (key.startsWith(persistedDirPrefix))
              add(key.slice(persistedDirPrefix.length));
          }
        }
      } catch (_) {}
      return [...names].sort();
    };
    const virtualDirectoryExists = (path) => {
      const logical = assetPath(path).replace(/^\/+|\/+$/g, "") || ".";
      return logical === "." || storedDir(logical) || virtualDirectory(logical).length > 0;
    };
    const result = (tag, value) => {
      const p = ny.alloc(memoryRef, 32) + 16;
      ny.writeI64(memoryRef, p - 16, 17n);
      ny.writeI64(memoryRef, p - 8, BigInt(tag));
      ny.writeI64(memoryRef, p, value);
      ny.markObject(memoryRef, p);
      return BigInt(p);
    };
    const virtualRead = (fd, ptr, len, off) => {
      const handle = virtualFiles.get(ny.int(fd));
      if (!handle) return -9n;
      const start = Math.max(0, handle.offset);
      const count = Math.max(0, Math.min(ny.int(len), handle.bytes.length - start));
      const dest = ny.ptr(ptr) + Math.max(0, ny.int(off));
      const mem = ny.u8(memoryRef);
      if (dest < 0 || dest + count > mem.byteLength) return -14n;
      mem.set(handle.bytes.subarray(start, start + count), dest);
      handle.offset = start + count;
      return BigInt(count);
    };
    const virtualWrite = (fd, ptr, len, off) => {
      const fdi = ny.int(fd);
      if ((fdi === 1 || fdi === 2) && !virtualFiles.has(fdi)) return ny.tag(consoleText(fdi, ptr, ny.int(len), ny.int(off)));
      const handle = virtualFiles.get(fdi);
      if (!handle || !handle.writable) return ny.tag(-13);
      const start = Math.max(0, handle.offset);
      const count = Math.max(0, ny.int(len));
      const source = ny.ptr(ptr) + Math.max(0, ny.int(off));
      const mem = ny.u8(memoryRef);
      if (source < 0 || source + count > mem.byteLength) return ny.tag(-14);
      if (start + count > handle.bytes.length) {
        const next = new Uint8Array(start + count);
        next.set(handle.bytes);
        handle.bytes = next;
      }
      handle.bytes.set(mem.subarray(source, source + count), start);
      handle.offset = start + count;
      persistBytes(handle.path, handle.bytes);
      return ny.tag(count);
    };
    // fd 1 and 2 have no VFS handle: they go to the browser console.
    const consoleText = (fd, ptr, len, off) => {
      const count = Math.max(0, Number(BigInt.asIntN(64, BigInt(len || 0))));
      const source = ny.ptr(ptr) + Math.max(0, Number(BigInt.asIntN(64, BigInt(off || 0))));
      const text = new TextDecoder().decode(ny.u8(memoryRef).subarray(source, source + count)).replace(/\n$/, "");
      if (text) (fd === 2 ? console.warn : console.log)(text);
      return count;
    };
    const virtualWriteRaw = (fd, ptr, len, off) => {
      const fdn = Number(BigInt.asIntN(64, BigInt(fd || 0)));
      if ((fdn === 1 || fdn === 2) && !virtualFiles.has(fdn)) return BigInt(consoleText(fdn, ptr, len, off));
      const handle = virtualFiles.get(fdn);
      if (!handle || !handle.writable) return -13n;
      const start = Math.max(0, handle.offset);
      const count = Math.max(0, Number(BigInt.asIntN(64, BigInt(len || 0))));
      const source = ny.ptr(ptr) + Math.max(0, Number(BigInt.asIntN(64, BigInt(off || 0))));
      const mem = ny.u8(memoryRef);
      if (source < 0 || source + count > mem.byteLength) return -14n;
      if (start + count > handle.bytes.length) {
        const next = new Uint8Array(start + count);
        next.set(handle.bytes);
        handle.bytes = next;
      }
      handle.bytes.set(mem.subarray(source, source + count), start);
      handle.offset = start + count;
      persistBytes(handle.path, handle.bytes);
      return BigInt(count);
    };
    const webFetch = (url) => {
      if (!asyncifyRef.controller)
        throw new Error("browser fetch requires Asyncify instrumentation");
      const target = ny.text(memoryRef, url, 0);
      return asyncifyRef.controller.fetch(async () => {
        try {
          const response = await globalThis.fetch(target, { credentials: "same-origin" });
          if (!response.ok) return 0n;
          return ny.string(memoryRef, await response.text());
        } catch (_) {
          return 0n;
        }
      });
    };
    const withClipboardGesture = (operation) => {
      if (navigator.userActivation && navigator.userActivation.isActive)
        return operation();
      canvas.dataset.clipboardState = "waiting-for-gesture";
      return new Promise((resolve) => {
        let settled = false;
        let timer = null;
        const finish = (value) => {
          if (settled) return;
          settled = true;
          if (timer !== null) clearTimeout(timer);
          canvas.removeEventListener("click", onClick);
          resolve(value);
        };
        const onClick = () => {
          canvas.dataset.clipboardState = "gesture-received";
          Promise.resolve().then(operation).then(finish, () => finish(null));
        };
        canvas.addEventListener("click", onClick, { once: true });
        timer = setTimeout(() => {
          canvas.dataset.clipboardState = "gesture-timeout";
          finish(null);
        }, 20000);
      });
    };
    const webClipboardWrite = (text) => {
      if (!asyncifyRef.controller || !navigator.clipboard || typeof navigator.clipboard.writeText !== "function")
        return NY_FALSE;
      const value = ny.text(memoryRef, text, 0);
      return asyncifyRef.controller.fetch(async () => {
        try {
          const result = await withClipboardGesture(() => navigator.clipboard.writeText(value).then(() => true));
          canvas.dataset.clipboardWrite = result === true ? "1" : "0";
          return result === true ? NY_TRUE : NY_FALSE;
        } catch (_) {
          canvas.dataset.clipboardWrite = "error";
          return NY_FALSE;
        }
      });
    };
    const webClipboardRead = () => {
      if (!asyncifyRef.controller || !navigator.clipboard || typeof navigator.clipboard.readText !== "function")
        return 0n;
      return asyncifyRef.controller.fetch(async () => {
        try {
          const result = await withClipboardGesture(() => navigator.clipboard.readText());
          canvas.dataset.clipboardRead = typeof result === "string" ? result : "error";
          return typeof result === "string" ? ny.string(memoryRef, result) : 0n;
        } catch (_) {
          canvas.dataset.clipboardRead = "error";
          return 0n;
        }
      });
    };
    const websocketRecord = (handle) => {
      const raw = Number(BigInt.asIntN(64, BigInt(handle || 0)));
      if (webSockets.has(raw)) return webSockets.get(raw);
      const tagged = ny.int(handle);
      if (webSockets.has(tagged)) return webSockets.get(tagged);
      return undefined;
    };
    const websocketOpen = (url) => {
      try {
        if (typeof globalThis.WebSocket !== "function") return 0n;
        const target = ny.text(memoryRef, url, 0);
        if (!/^wss?:\/\//i.test(target)) return 0n;
        const socket = new globalThis.WebSocket(target);
        const id = nextWebSocket++;
        const record = { socket, state: "CONNECTING", messages: [] };
        webSockets.set(id, record);
        socket.addEventListener("open", () => { record.state = "OPEN"; });
        socket.addEventListener("message", (event) => {
          if (typeof event.data === "string") record.messages.push(event.data);
        });
        socket.addEventListener("error", () => { record.state = "ERROR"; });
        socket.addEventListener("close", () => { record.state = "CLOSED"; });
        return ny.tag(id);
      } catch (_) {
        return 0n;
      }
    };
    const websocketState = (handle) => {
      const record = websocketRecord(handle);
      if (!record) return 0n;
      const states = ["CONNECTING", "OPEN", "CLOSING", "CLOSED"];
      const state = states[record.socket.readyState] || record.state || "ERROR";
      record.state = state;
      return ny.string(memoryRef, state);
    };
    const websocketSend = (handle, text) => {
      const record = websocketRecord(handle);
      if (!record || record.socket.readyState !== 1) return NY_FALSE;
      try {
        record.socket.send(ny.text(memoryRef, text, 0));
        return NY_TRUE;
      } catch (_) {
        return NY_FALSE;
      }
    };
    const websocketReceive = (handle) => {
      const record = websocketRecord(handle);
      if (!record || record.messages.length === 0) return 0n;
      return ny.string(memoryRef, record.messages.shift());
    };
    const websocketClose = (handle) => {
      const record = websocketRecord(handle);
      if (!record) return NY_FALSE;
      try {
        record.state = "CLOSING";
        record.socket.close();
        return NY_TRUE;
      } catch (_) {
        return NY_FALSE;
      }
    };
    const fastDictKey = (key) => {
      if (typeof key === "bigint") {
        if ((key & 1n) === 1n) return key >> 1n;
        if (key > 0n && key <= 0xffffffffn) {
          const kp = Number(key);
          if (kp < (memoryRef.heapStart || 0)) {
            let k = staticCStrToJs.get(kp);
            if (k === undefined) {
              k = webDictKey(key);
              if (typeof k === "string" && staticCStrToJs.size < 8192) staticCStrToJs.set(kp, k);
            }
            return k;
          }
        }
      }
      return webDictKey(key);
    };
    const dictKeyHashCache = new Map();
    const dictKeyAsciiCache = new Map();
    const staticKeyByStr = new Map();
    let internedKeyCount = 0;
    const isAsciiStr = (s) => {
      if (typeof s !== "string" || s.length > 128) return false;
      const c = dictKeyAsciiCache.get(s);
      if (c !== undefined) return c;
      let ok = true;
      for (let i = 0; i < s.length; i++) {
        if (s.charCodeAt(i) >= 128) { ok = false; break; }
      }
      if (dictKeyAsciiCache.size < 8192) dictKeyAsciiCache.set(s, ok);
      return ok;
    };
    const canonicalKeyPtr = (key, name) => {
      if (!memoryRef._dictCacheV2) return cacheableKeyPtr(key);
      if (typeof name !== "string" || !isAsciiStr(name)) return 0;
      const existing = staticKeyByStr.get(name);
      if (existing) return existing;
      if (typeof key === "bigint" && (key & 1n) === 0n && key > 0n && key <= 0xffffffffn) {
        const kp = Number(key);
        if (kp < (memoryRef.heapStart || 0) || (memoryRef._gcWarmupHeap && kp < memoryRef._gcWarmupHeap)) {
          const t = kp < (memoryRef.heapStart || 0) ? 120n : ny.tagof(memoryRef, key);
          if (kp < (memoryRef.heapStart || 0) || t === 120n || t === 121n) {
            if (staticKeyByStr.size < 8192) staticKeyByStr.set(name, kp);
            return kp;
          }
        }
      }
      if (internedKeyCount < 4096 && name.length > 0 && name.length <= 64) {
        const raw = ny.alloc(memoryRef, 16 + name.length + 1);
        const u8 = ny.u8(memoryRef);
        const p = raw + 16;
        const dv = memoryRef._dv;
        dv.setUint32(raw, (name.length << 1) | 1, true);
        dv.setUint32(raw + 4, 0, true);
        dv.setUint32(raw + 8, 120, true);
        dv.setUint32(raw + 12, 0, true);
        for (let i = 0; i < name.length; i++) u8[p + i] = name.charCodeAt(i);
        u8[p + name.length] = 0;
        internedKeyCount++;
        staticKeyByStr.set(name, p);
        return p;
      }
      return 0;
    };
    const hashDictKey = (k) => {
      if (typeof k === "string") {
        const cached = dictKeyHashCache.get(k);
        if (cached !== undefined) return cached;
        let h = 2166136261 >>> 0;
        for (let i = 0; i < k.length; i++) {
          h = Math.imul(h ^ k.charCodeAt(i), 16777619) >>> 0;
        }
        if (dictKeyHashCache.size < 8192) dictKeyHashCache.set(k, h);
        return h;
      }
      const n = Number(BigInt.asUintN(32, typeof k === "bigint" ? k : BigInt(k || 0)));
      return Math.imul(n ^ 0x9e3779b1, 16777619) >>> 0;
    };
    const cacheableKeyPtr = (key) => {
      if (typeof key !== "bigint" || (key & 1n) !== 0n || key <= 0n || key > 0xffffffffn) return 0;
      const kp = Number(key);
      if (kp < (memoryRef.heapStart || 0)) return kp;
      // Never cache transient swept str_pool pointers as dict cache keys.
      if (memoryRef._gcWarmupHeap && kp >= memoryRef._gcWarmupHeap) return 0;
      const t = ny.tagof(memoryRef, key);
      return (t === 120n || t === 121n) ? kp : 0;
    };
    const dictSetHash = (dp, kh) => {
      let h = (Math.imul(dp, 0x9e3779b1) ^ Math.imul(kh, 0x85ebca6b)) >>> 0;
      h = (h ^ (h >>> 16)) >>> 0;
      return h & 65535;
    };
    const dictKeySlot = (dp, kh) => {
      let h = (Math.imul(dp, 0x9e3779b1) ^ kh) >>> 0;
      h = (h ^ (h >>> 16)) >>> 0;
      return h & 65535;
    };
    const bumpDictGen = (dp) => {
      if (!dp) return;
      const bytes = ny.u8(memoryRef);
      if (memoryRef._dictKeyGenPtr) {
        if (bytes.byteLength >= dp + 12) {
          const gi = (dp + 8) >>> 2;
          memoryRef._u32[gi] = (memoryRef._u32[gi] + 1) >>> 0;
        }
        return;
      }
      if (!memoryRef._dictGenPtr) return;
      const base = memoryRef._dictGenPtr;
      if (bytes.byteLength >= base + 32768) {
        const slot = (dp >>> 3) & 8191;
        const u32 = memoryRef._u32;
        const idx = (base >>> 2) + slot;
        u32[idx] = (u32[idx] + 1) >>> 0;
      }
    };
    const bumpDictKeyGen = (dp, kh) => {
      if (!dp) return;
      if (!memoryRef._dictKeyGenPtr) { bumpDictGen(dp); return; }
      const bytes = ny.u8(memoryRef);
      const base = memoryRef._dictKeyGenPtr;
      if (bytes.byteLength >= base + 262144) {
        const slot = dictKeySlot(dp, kh);
        const u32 = memoryRef._u32;
        const idx = (base >>> 2) + slot;
        u32[idx] = (u32[idx] + 1) >>> 0;
      }
    };
    const syncDictSize = (dp, size) => {
      if (dp >= 16) ny.writeI64(memoryRef, dp - 16, ny.tag(size));
    };
    let dictCacheToggle = 0;
    const cacheDictHit = (dp, kp, kh, val, found, keyName) => {
      if (!memoryRef._dictGenPtr || !dp || !kp) return;
      if (!memoryRef._dictCachePtr && memoryRef._initDictCache) {
        memoryRef._dictCachePtr = memoryRef._initDictCache() >>> 0;
      }
      if (!memoryRef._dictCachePtr) return;
      const bytes = ny.u8(memoryRef);
      const cbase = memoryRef._dictCachePtr;
      const gbase = memoryRef._dictGenPtr;
      const kgbase = memoryRef._dictKeyGenPtr || 0;
      if (kgbase) {
        const v2 = Boolean(memoryRef._dictCacheV2);
        if (v2 && (typeof keyName !== "string" || !isAsciiStr(keyName))) return;
        if (bytes.byteLength < cbase + 65536 * 2 * 32 || bytes.byteLength < kgbase + 262144 || bytes.byteLength < dp + 12) return;
        const u32 = memoryRef._u32;
        const dg = u32[(dp + 8) >>> 2];
        const keySlot = dictKeySlot(dp, kh);
        const kg = u32[(kgbase >>> 2) + keySlot];
        const set = dictSetHash(dp, v2 ? kh : kp);
        const off0 = cbase + set * 64;
        const off1 = off0 + 32;
        const i0 = off0 >>> 2;
        const i1 = off1 >>> 2;
        const d0 = u32[i0], k0 = u32[i0 + 1];
        const d1 = u32[i1], k1 = u32[i1 + 1];
        let oi;
        if (d0 === dp && k0 === kp) oi = i0;
        else if (d1 === dp && k1 === kp) oi = i1;
        else if (d0 === 0) oi = i0;
        else if (d1 === 0) oi = i1;
        else {
          const g0 = u32[i0 + 2], ks0 = u32[i0 + 4], kg0 = u32[i0 + 3];
          const curDg0 = u32[(d0 + 8) >>> 2];
          if (u32[d0 >>> 2] !== 0x44494354 || g0 !== curDg0 || kg0 !== u32[(kgbase >>> 2) + (ks0 & 65535)]) oi = i0;
          else {
            const g1 = u32[i1 + 2], ks1 = u32[i1 + 4], kg1 = u32[i1 + 3];
            const curDg1 = u32[(d1 + 8) >>> 2];
            if (u32[d1 >>> 2] !== 0x44494354 || g1 !== curDg1 || kg1 !== u32[(kgbase >>> 2) + (ks1 & 65535)]) oi = i1;
            else oi = ((dictCacheToggle++) & 1) ? i1 : i0;
          }
        }
        const vb = found ? (typeof val === "bigint" ? val : BigInt(val || 0)) : 0n;
        u32[oi] = dp;
        u32[oi + 1] = kp;
        u32[oi + 2] = dg;
        u32[oi + 3] = kg;
        u32[oi + 4] = keySlot;
        u32[oi + 5] = v2 ? ((found ? 5 : 6) | (keyName.length << 8)) : (found ? 1 : 2);
        u32[oi + 6] = Number(BigInt.asUintN(32, vb));
        u32[oi + 7] = Number(BigInt.asUintN(32, vb >> 32n));
        return;
      }
      // Legacy fallback layout (older bundles without __ny_web_dict_key_gen).
      const fixed = cbase < memoryRef._heapBase;
      const slots = fixed ? 8192 : 65536;
      if (fixed && (!found || cbase + slots * 24 > memoryRef._heapBase)) return;
      if (bytes.byteLength < cbase + slots * 24 || bytes.byteLength < gbase + 32768) return;
      const slot = ((dp >>> 3) ^ Math.imul(kp, 0x9e3779b1)) & (slots - 1);
      const gen = memoryRef._u32[(gbase >>> 2) + ((dp >>> 3) & 8191)];
      const dv = memoryRef._dv;
      const off = cbase + slot * 24;
      dv.setUint32(off, dp, true);
      dv.setUint32(off + 4, kp, true);
      dv.setUint32(off + 8, gen, true);
      dv.setUint32(off + 12, fixed ? 0 : (found ? 1 : 2), true);
      dv.setBigInt64(off + 16, found ? (typeof val === "bigint" ? val : BigInt(val || 0)) : 0n, true);
    };
    const setDictEntry = (dp, table, keyWord, k, value) => {
      if (table.has(k) && table.get(k) === value) return;
      ny.pinYoung(memoryRef, value, dp);
      const oldSize = table.size;
      table.set(k, value);
      if (table.size !== oldSize) syncDictSize(dp, table.size);
      const kh = hashDictKey(k);
      bumpDictKeyGen(dp, kh);
      const kp = canonicalKeyPtr(keyWord, k);
      if (kp) cacheDictHit(dp, kp, kh, value, true, k);
    };
    let cstrToggle = 0;
    const cacheStaticCStr = (p, res) => {
      if (!memoryRef._cstrCachePtr || !memoryRef._cstrCacheValsPtr || !p || !res) return;
      const bytes = ny.u8(memoryRef);
      const pb = memoryRef._cstrCachePtr;
      const vb = memoryRef._cstrCacheValsPtr;
      if (memoryRef._dictKeyGenPtr) {
        if (bytes.byteLength < pb + 16384 * 4 || bytes.byteLength < vb + 16384 * 8) return;
        let h = Math.imul(p, 0x9e3779b1) >>> 0;
        h = (h ^ (h >>> 16)) >>> 0;
        const base = (h & 8191) * 2;
        const u32 = memoryRef._u32;
        const p0 = u32[(pb >>> 2) + base];
        const p1 = u32[(pb >>> 2) + base + 1];
        let slot;
        if (p0 === p || p0 === 0) slot = base;
        else if (p1 === p || p1 === 0) slot = base + 1;
        else slot = base + ((cstrToggle++) & 1);
        const dv = memoryRef._dv;
        dv.setUint32(pb + slot * 4, p, true);
        dv.setBigInt64(vb + slot * 8, typeof res === "bigint" ? res : BigInt(res || 0), true);
        return;
      }
      if (bytes.byteLength < pb + 4096 * 4 || bytes.byteLength < vb + 4096 * 8) return;
      const slot = ((p >>> 2) ^ Math.imul(p, 0x9e3779b1)) & 4095;
      const dv = ny.dv(memoryRef);
      dv.setUint32(pb + slot * 4, p, true);
      dv.setBigInt64(vb + slot * 8, typeof res === "bigint" ? res : BigInt(res || 0), true);
    };
    const newWebDict = () => {
      let handle, reused = false;
      if (memoryRef._freeDictHandles && memoryRef._freeDictHandles.length > 0) {
        handle = memoryRef._freeDictHandles.pop();
        reused = true;
      } else {
        handle = ny.alloc(memoryRef, 32) + 16;
      }
      const dv = ny.dv(memoryRef);
      dv.setBigInt64(handle - 16, 1n, true); // ny.tag(0)
      dv.setBigInt64(handle - 8, 101n, true);
      dv.setUint32(handle, 0x44494354, true); // DICT_GC_MAGIC
      dv.setUint32(handle + 4, 0, true);
      if (!reused) dv.setUint32(handle + 8, 0, true); // private per-dict generation
      globalThis.__nyWebDicts[handle] = new Map();
      ny.markObject(memoryRef, handle);
      if (memoryRef._gcWarmupHeap && handle >= memoryRef._gcWarmupHeap) {
        (memoryRef._youngDicts ||= new Map()).set(handle, 0);
        memoryRef._youngDictAllocs = (memoryRef._youngDictAllocs || 0) + 1;
      }
      return BigInt(handle);
    };
    return {
      ny_web_alloc_flt_slab: (bytes) => {
        const n = Number(bytes) || 0;
        if (n <= 0) return 0;
        return ny.alloc(memoryRef, n) >>> 0;
      },
      rt_argc: () => ny.tag(refreshRunArgv(meta).length),
      "core.primitives.argc": () => ny.tag(refreshRunArgv(meta).length),
      rt_argv: () => 0n,
      rt_runtime_tag: (v) => {
        // rt_runtime_tag receives a tagged Ny string and returns a tagged integer tag.
        // Used by the RT_DEF("__runtime_tag") path when the arg is not a compile-time literal.
        const name = ny.text(memoryRef, v, 0);
        return ny.tag(nyRuntimeTagRaw(name));
      },
      "core.primitives.runtime_tag_raw": (v) => {
        // Surface-level runtime_tag_raw — called from module-init for global def constants
        // like _CORE_TAG_LIST = runtime_tag_raw("list"). Receives tagged Ny string, returns
        // tagged integer matching rt_runtime_tag_raw_name in src/code/backend/runtime/shared.h.
        const name = ny.text(memoryRef, v, 0);
        return ny.tag(nyRuntimeTagRaw(name));
      },
      rt_bytes_new: (n) => {
        const x = BigInt.asIntN(64, BigInt(n || 0));
        const length = Math.max(0, Number((x & 1n) === 1n ? x >> 1n : x));
        cm_setup: {
          const base = ny.alloc(memoryRef, length + 16);
          ny.u8(memoryRef).fill(0, base, base + length + 16);
          const p = base + 16;
          ny.writeI64(memoryRef, p - 16, ny.tag(length));
          ny.writeI64(memoryRef, p - 8, 122n);
          ny.markObject(memoryRef, p);
          return BigInt(p);
        }
      },
      rt_bytes_new_raw: (n) => {
        const length = Math.max(0, Number(BigInt.asIntN(64, BigInt(n || 0))));
        const base = ny.alloc(memoryRef, length + 16);
        ny.u8(memoryRef).fill(0, base, base + length + 16);
        const p = base + 16;
        ny.writeI64(memoryRef, p - 16, ny.tag(length));
        ny.writeI64(memoryRef, p - 8, 122n);
        ny.markObject(memoryRef, p);
        return BigInt(p);
      },
      rt_read_fd_raw: (fd, buffer, length) => {
        const handle = virtualFiles.get(Number(BigInt.asIntN(64, BigInt(fd || 0))));
        if (!handle) return -9n;
        const start = Math.max(0, handle.offset);
        const count = Math.max(0, Math.min(Number(BigInt.asIntN(64, BigInt(length || 0))), handle.bytes.length - start));
        const dest = ny.ptr(buffer);
        const mem = ny.u8(memoryRef);
        if (dest < 0 || dest + count > mem.byteLength) return -14n;
        mem.set(handle.bytes.subarray(start, start + count), dest);
        handle.offset = start + count;
        return BigInt(count);
      },
      rt_malloc: size => allocateRaw(ny.int(size)),
      rt_malloc_i64: size => allocateRaw(Number(size)),
      rt_ptr_add_i64: (pointer, offset) => BigInt.asIntN(64, BigInt(pointer || 0) + BigInt(offset || 0)),
      rt_copy_mem_raw: (destination, source, length) => {
        const mem = ny.u8(memoryRef);
        const dst = Number(BigInt.asIntN(64, BigInt(destination || 0)));
        const src = Number(BigInt.asIntN(64, BigInt(source || 0)));
        const n = Math.max(0, Number(BigInt.asIntN(64, BigInt(length || 0))));
        if (dst >= 0 && src >= 0 && dst + n <= mem.length && src + n <= mem.length)
          mem.copyWithin(dst, src, src + n);
        return BigInt(destination || 0);
      },
      rt_result_ok: (value) => result(104, value),
      rt_result_err: (value) => result(105, value),
      rt_result_unwrap_raw: (value) => {
        const pointer = ny.ptr(value);
        return pointer > 0 ? runtimeAnyToI64(ny.readI64(memoryRef, pointer)) : 0n;
      },
      rt_web_present_rgba: (pixels, width, height) => {
        const controller = asyncifyRef.controller;
        if (controller?.rewinding()) controller.finishRewind();
        else {
          presentPixels(memoryRef, pixels, width, height);
          controller?.yieldFrame();
        }
        return ny.tag(0);
      },
      rt_web_test_report_touch: (count, x, y) => {
        const rawNumber = (value) => Number(BigInt.asIntN(64, BigInt(value || 0)));
        const dynamicNumber = (value) => {
          const v = BigInt.asIntN(64, BigInt(value || 0));
          if (v === NY_TRUE) return 1;
          if (v === NY_FALSE) return 0;
          return Number(ny.numeric(memoryRef, v));
        };
        canvas.dataset.touchCount = String(rawNumber(count));
        canvas.dataset.touchX = String(dynamicNumber(x));
        canvas.dataset.touchY = String(dynamicNumber(y));
        return NY_TRUE;
      },
      rt_web_test_report_gamepad: (count, buttonA, leftX) => {
        const pads = readGamepads();
        let mappedButtonA = 0;
        let mappedLeftX = 0;
        if (pads[0]) {
          const pressed = (pads[0].buttons || [])[0];
          mappedButtonA = pressed && pressed.pressed ? 1 : 0;
          mappedLeftX = Number((pads[0].axes || [])[0]) || 0;
        }
        canvas.setAttribute("data-gamepad-count", String(pads.length));
        canvas.setAttribute("data-gamepad-buttonA", String(mappedButtonA));
        canvas.setAttribute("data-gamepad-leftX", String(mappedLeftX));
        return NY_TRUE;
      },
      rt_value_get_tagged: (value, key, fallback = 0n) => {
        const dp = ny.ptr(value);
        const table = globalThis.__nyWebDicts[dp];
        if (table) {
          const name = fastDictKey(key);
          const has = table.has(name);
          const res = has ? table.get(name) : fallback;
          const kp = canonicalKeyPtr(key, name);
          if (kp) cacheDictHit(dp, kp, hashDictKey(name), res, has, name);
          return res;
        }
        const index = runtimeAnyToI64(key);
        const tbuf = ny.getTbuf(memoryRef, dp);
        if (tbuf) {
          const i = Number(index);
          const at = i < 0 ? ny.tbufSyncCount(memoryRef, tbuf) + i : i;
          const found = tbufReadValue(tbuf, at);
          return found === null ? fallback : found;
        }
        return ny.listGet(memoryRef, value, ny.tag(Number(index)), fallback);
      },
      rt_value_index_read_tagged: (value, key, fallback = 0n) => {
        const dp = ny.ptr(value);
        const table = globalThis.__nyWebDicts[dp];
        if (table) {
          const name = fastDictKey(key);
          const has = table.has(name);
          const res = has ? table.get(name) : fallback;
          const kp = canonicalKeyPtr(key, name);
          if (kp) cacheDictHit(dp, kp, hashDictKey(name), res, has, name);
          return res;
        }
        const index = runtimeAnyToI64(key);
        const tbuf = ny.getTbuf(memoryRef, dp);
        if (tbuf) {
          const at = Number(index);
          const resolved = at < 0 ? ny.tbufSyncCount(memoryRef, tbuf) + at : at;
          const found = tbufReadValue(tbuf, resolved);
          return found === null ? fallback : found;
        }
        return ny.listGet(memoryRef, value, ny.tag(Number(index)), fallback);
      },
      rt_value_set_tagged: (value, key, item) => {
        const dp = ny.ptr(value);
        const table = globalThis.__nyWebDicts[dp];
        if (table) {
          setDictEntry(dp, table, key, webDictKey(key), item);
          return value;
        }
        const tbuf = ny.getTbuf(memoryRef, dp);
        if (tbuf) {
          const count = ny.tbufSyncCount(memoryRef, tbuf);
          const i = Number(runtimeAnyToI64(key));
          if (i >= 0 && i < (tbuf.capacity || count)) {
            tbufWriteValue(tbuf.ptr, tbuf, i, item);
            tbuf.count = Math.max(count, i + 1);
            ny.tbufWriteCount(memoryRef, tbuf);
          }
          return value;
        }
        const idx = Number(runtimeAnyToI64(key));
        if (idx >= 0) ny.listSet(memoryRef, value, ny.tag(idx), item);
        return value;
      },
      rt_raw_word_tag: (value) => {
        const x = BigInt.asIntN(64, BigInt(value || 0));
        if (x === 0n) return 0n;
        const pointer = Number(x);
        if (globalThis.__nyWebTbufs[pointer]) return 100n;
        if (globalThis.__nyWebDicts[pointer]) return 101n;
        const tag = ny.tagof(memoryRef, x);
        if (tag >= 100n && tag <= 255n) return tag;
        return 3n;
      },
      rt_tag_or_raw_int: (value) => {
        const tag = ny.tagof(memoryRef, value);
        const x = BigInt.asIntN(64, BigInt(value || 0));
        if (tag >= 100n && tag <= 255n) return tag;
        if (tag === 110n) return 110n;
        if ((x & 1n) === 1n) return 1n;
        return 1n;
      },
      rt_tag_native: (address) => BigInt.asIntN(64, BigInt(address || 0)),
      rt_type_name: (value) => {
        const t = ny.tagof(memoryRef, value);
        const x = BigInt.asIntN(64, BigInt(value || 0));
        if (x === 0n) return runtimeCStringPtr("nil");
        if (x === NY_TRUE || x === NY_FALSE) return runtimeCStringPtr("bool");
        if (t === 100n) return runtimeCStringPtr("list");
        if (t === 101n) return runtimeCStringPtr("dict");
        if (t === 102n) return runtimeCStringPtr("set");
        if (t === 103n) return runtimeCStringPtr("tuple");
        if (t === 110n) return runtimeCStringPtr("float");
        if (t === 120n || t === 121n) return runtimeCStringPtr("str");
        if (t === 122n) return runtimeCStringPtr("bytes");
        if (t === 130n) return runtimeCStringPtr("bigint");
        if ((x & 1n) === 1n) return runtimeCStringPtr("int");
        return runtimeCStringPtr("unknown");
      },
      rt_type_name_tagged: (value, tag) => {
        if (tag === NY_TRUE || tag === NY_FALSE) return runtimeCStringPtr("bool");
        return runtimeCStringPtr(
          BigInt.asIntN(64, BigInt(tag || 0)) === 100n ? "list" :
          BigInt.asIntN(64, BigInt(tag || 0)) === 101n ? "dict" :
          BigInt.asIntN(64, BigInt(tag || 0)) === 120n ? "str" : "unknown");
      },
      rt_ffi_untag_ptr: (value) => {
        const x = BigInt.asIntN(64, BigInt(value || 0));
        return (x & 1n) === 1n ? (x >> 1n) : x;
      },
      rt_value_is_ptr: (v) => {
        const x = BigInt.asIntN(64, BigInt(v || 0));
        return x === 0n || (x & 1n) === 1n || x <= 4096n || x >= 0x80000000000n ? 0n : 1n;
      },
      rt_native_is_int: (v) => {
        const x = BigInt.asIntN(64, BigInt(v || 0));
        if ((x & 1n) === 1n || x <= 4096n) return 1n;
        if (ny.tagof(memoryRef, x) !== 0n) return 0n;
        return x >= 0n ? 1n : 0n;
      },
      rt_value_get_f64: (value, key, fallback = 0n) => {
        const table = globalThis.__nyWebDicts[ny.ptr(value)];
        if (table) {
          const name = webDictKey(key);
          const found = table.has(name) ? table.get(name) : fallback;
          return Number(ny.numeric(memoryRef, found));
        }
        const index = runtimeAnyToI64(key);
        const tbuf = globalThis.__nyWebTbufs[ny.ptr(value)];
        if (tbuf) {
          const i = Number(index);
          const at = i < 0 ? ny.tbufSyncCount(memoryRef, tbuf) + i : i;
          const seen = tbufReadValue(tbuf, at);
          const found = seen === null ? fallback : seen;
          return Number(ny.numeric(memoryRef, found));
        }
        return Number(ny.numeric(memoryRef, ny.listGet(memoryRef, value, ny.tag(Number(index)), fallback)));
      },
      rt_any_to_f64: (value) => Number(ny.numeric(memoryRef, value)),
      rt_f64_to_i64: (value) => {
        const x = Number(value);
        return Number.isFinite(x) ? BigInt.asIntN(64, BigInt(Math.trunc(x))) : 0n;
      },
      rt_init_str_raw: (value, length) => {
        const p = ny.ptr(value);
        const n = Number(BigInt.asIntN(64, BigInt(length || 0)));
        const bytes = ny.u8(memoryRef);
        if (p > 16 && n >= 0 && p <= bytes.length) {
          const view = new DataView(bytes.buffer);
          view.setBigInt64(p - 8, 120n, true);
          view.setBigInt64(p - 16, ny.tag(n), true);
          ny.markObject(memoryRef, p);
        }
        return value;
      },
      rt_realloc: (pointer, size) => resizeRaw(pointer, ny.int(size)),
      rt_free: freeRaw,
      rt_free_raw: freeRaw,
      // Local release is an optional ownership hint. Forwarding lists and
      // strings can share storage in this host, so leave those in the arena.
      rt_free_local: () => 0n,
      rt_free_local_str: () => 0n,
      rt_free_local_if_ne: () => 0n,
      rt_free_temp_guard1: () => 0n,
      rt_free_temp_guard2: () => 0n,
      rt_free_temp_guard3: () => 0n,
      rt_free_temp_loop: () => 0n,
      rt_heap_collect_raw: () => ny.tag(0),
      rt_alloc_string: (value) => ny.string(memoryRef, runtimeCString(value)),
      rt_cstr_to_str: (value) => {
        if (value === 0n || value === 0) return 0n;
        const p = typeof value === "bigint" ? Number(value) : Number(value || 0);
        const heapStart = memoryRef.heapStart || 0;
        if (p > 0 && p < heapStart) {
          const cached = staticCStrToManaged.get(p);
          if (cached !== undefined) {
            cacheStaticCStr(p, cached);
            return cached;
          }
        }
        const x = typeof value === "bigint" ? BigInt.asIntN(64, value) : BigInt.asIntN(64, BigInt(value || 0));
        if (x === 0n) return 0n;
        const tag = ny.tagof(memoryRef, x);
        if (tag === 120n || tag === 121n) return x;
        const s = runtimeCString(x);
        const res = ny.string(memoryRef, s);
        if (p > 0 && p < heapStart && tag === 0n) {
          staticCStrToManaged.set(p, res);
          cacheStaticCStr(p, res);
          if (memoryRef._internedStrings) memoryRef._internedStrings.set(Number(res), s);
        }
        return res;
      },
      rt_cstr_to_str_len: (value, length) => {
        const x = BigInt.asIntN(64, BigInt(value || 0));
        if (x === 0n) return 0n;
        const tag = ny.tagof(memoryRef, x);
        if (tag === 120n || tag === 121n) return x;
        const start = ny.ptr(x);
        const count = ny.int(length);
        if (start <= 0 || count < 0) return 0n;
        return ny.string(memoryRef, dec.decode(ny.u8(memoryRef).subarray(start, start + count)));
      },
      rt_cstr_len: runtimeCstrLen,
      rt_str_eq: (a, b) => ny.bool(runtimeText(a) === runtimeText(b)),
      rt_bool_to_cstr: (value) => {
        const truth = BigInt.asIntN(64, BigInt(value || 0)) === 1n || BigInt.asIntN(64, BigInt(value || 0)) === NY_TRUE;
        return runtimeCStringPtr(truth ? "true" : "false");
      },
      rt_f64_to_cstr_raw: (value) => ny.string(memoryRef, String(Number(value))),
      rt_cstr_eq: (left, right) => BigInt(runtimeText(left) === runtimeText(right) ? 1 : 0),
      rt_cstr_replace: (value, oldValue, newValue) => {
        const source = runtimeText(value);
        const oldText = runtimeText(oldValue);
        const newText = runtimeText(newValue);
        const replaced = oldText ? source.split(oldText).join(newText) : source;
        return ny.string(memoryRef, replaced);
      },
      rt_cstr_concat: (left, right) => ny.string(memoryRef, runtimeText(left) + runtimeText(right)),
      rt_any_to_i64: runtimeAnyToI64,
      rt_i64_to_cstr_raw: (value) => ny.string(memoryRef, String(BigInt.asIntN(64, BigInt(value || 0)))),
      rt_any_to_cstr: runtimeAnyToCstr,
      rt_str_builder_new: (capacity = 0n) => {
        const id = nextMutex++;
        mutexes.add(id);
        globalThis.__nyWebBuilders = globalThis.__nyWebBuilders || new Map();
        globalThis.__nyWebBuilders.set(id, []);
        return BigInt(id);
      },
      rt_str_builder_append: (builder, value) => {
        const id = Number(BigInt.asIntN(64, BigInt(builder || 0)));
        const chunks = globalThis.__nyWebBuilders && globalThis.__nyWebBuilders.get(id);
        if (chunks) chunks.push(runtimeText(value));
        return builder;
      },
      rt_str_builder_append_byte: (builder, byte) => {
        const id = Number(BigInt.asIntN(64, BigInt(builder || 0)));
        const chunks = globalThis.__nyWebBuilders && globalThis.__nyWebBuilders.get(id);
        if (chunks) chunks.push(String.fromCharCode(Number(byte) & 255));
        return builder;
      },
      rt_str_builder_to_str: (builder) => {
        const id = Number(BigInt.asIntN(64, BigInt(builder || 0)));
        const chunks = globalThis.__nyWebBuilders && globalThis.__nyWebBuilders.get(id);
        return ny.string(memoryRef, chunks ? chunks.join("") : "");
      },
      rt_str_builder_free: (builder) => {
        const id = Number(BigInt.asIntN(64, BigInt(builder || 0)));
        if (globalThis.__nyWebBuilders) globalThis.__nyWebBuilders.delete(id);
        return 0n;
      },
      rt_untag: runtimeAnyToI64,
      rt_tag: (value) => (BigInt.asIntN(64, BigInt(value || 0)) << 1n) | 1n,
      rt_box_i64: (value) => (BigInt.asIntN(64, BigInt(value || 0)) << 1n) | 1n,
      rt_bool_not: (value) => {
        const v = BigInt.asIntN(64, BigInt(value || 0));
        return v === 0n || v === NY_FALSE ? 1n : 0n;
      },
      rt_value_tag: (value) => {
        const v = BigInt.asIntN(64, BigInt(value || 0));
        if (v === 0n) return 0n;
        const tag = ny.tagof(memoryRef, v);
        if (tag > 0n) return tag === 121n ? 120n : tag;
        if (ny.isFloat(memoryRef, v)) return 110n;
        return (v & 1n) === 1n ? 1n : 3n;
      },
      rt_i64_max: (left, right) => BigInt.asIntN(64, BigInt(left)) > BigInt.asIntN(64, BigInt(right)) ? BigInt(left) : BigInt(right),
      rt_i64_min: (left, right) => BigInt.asIntN(64, BigInt(left)) < BigInt.asIntN(64, BigInt(right)) ? BigInt(left) : BigInt(right),
      rt_f64_min: (a, b) => Math.min(Number(a), Number(b)),
      rt_shl_raw: (a, b) => {
        const x = BigInt.asIntN(64, BigInt(a || 0));
        const shift = Number(BigInt.asIntN(64, BigInt(b || 0)));
        if (shift < 0) return x;
        return shift >= 64 ? 0n : BigInt.asIntN(64, x << BigInt(shift));
      },
      rt_shr_raw: (a, b) => {
        const x = BigInt.asIntN(64, BigInt(a || 0));
        const shift = Number(BigInt.asIntN(64, BigInt(b || 0))) & 63;
        return BigInt.asIntN(64, x >> BigInt(shift));
      },
      rt_bshr_raw: (a, b) => {
        const x = BigInt.asUintN(64, BigInt(a || 0));
        const shift = Number(BigInt.asIntN(64, BigInt(b || 0)));
        if (shift < 0) return BigInt.asIntN(64, x);
        return shift >= 64 ? 0n : BigInt.asIntN(64, x >> BigInt(shift));
      },
      rt_and: (a, b) => bigintEncode(BigInt.asIntN(64, bigintDecode(a) & bigintDecode(b))),
      rt_or: (a, b) => bigintEncode(BigInt.asIntN(64, bigintDecode(a) | bigintDecode(b))),
      rt_xor: (a, b) => bigintEncode(BigInt.asIntN(64, bigintDecode(a) ^ bigintDecode(b))),
      rt_not: (a) => bigintEncode(BigInt.asIntN(64, ~bigintDecode(a))),
      rt_shl: (a, b) => {
        const x = bigintDecode(a);
        const shift = Number(bigintDecode(b));
        if (shift < 0) return bigintEncode(x);
        return bigintEncode(BigInt.asIntN(64, x << BigInt(shift & 127)));
      },
      rt_shr: (a, b) => {
        const x = bigintDecode(a);
        const shift = Number(bigintDecode(b));
        if (shift < 0) return bigintEncode(x);
        return bigintEncode(shift >= 64 ? (x < 0n ? -1n : 0n) : BigInt.asIntN(64, x >> BigInt(shift)));
      },
      rt_atoi: (value) => {
        const match = runtimeText(value).trimStart().match(/^[+-]?\d+/);
        if (!match) return 0n;
        const parsed = BigInt(match[0]);
        return parsed > 0x7fffffffffffffffn ? 0x7fffffffffffffffn
          : parsed < -0x8000000000000000n ? -0x8000000000000000n : parsed;
      },
      rt_atof: (value) => Number.parseFloat(runtimeText(value)) || 0,
      rt_tty_isatty: () => ny.tag(0),
      rt_tty_isatty_raw: () => 0n,
      rt_monotonic_ns_raw: () => BigInt(Math.floor(performance.now() * 1e6)),
      rt_time_seconds: () => BigInt(Math.floor(Date.now() / 2000) * 2),
      rt_time_milliseconds: () => BigInt(Math.floor(Date.now() / 2) * 2),
      rt_ticks_ns: () => BigInt(Math.floor(performance.now() * 5e5) * 2),
      rt_msleep_ms: (ms = 0n) => {
        if (!asyncifyRef.controller)
          throw new Error("rt_msleep_ms requires Asyncify instrumentation");
        asyncifyRef.controller.sleep(ny.int(ms));
        return ny.tag(0);
      },
      rt_mutex_new: () => {
        const handle = nextMutex;
        nextMutex += 8;
        mutexes.add(handle);
        return BigInt(handle);
      },
      rt_mutex_lock64: (handle) => mutexes.has(ny.ptr(handle)) ? 0n : -1n,
      rt_mutex_unlock64: (handle) => mutexes.has(ny.ptr(handle)) ? 0n : -1n,
      rt_mutex_free: (handle) => { mutexes.delete(ny.ptr(handle)); return 0n; },
      rt_envc_raw: () => 0n,
      rt_envp: () => 0n,
      // The browser has no process environment. Variables come from the
      // demo entry (meta.env) and the page URL (?env=NAME=VALUE;NAME=VALUE).
      rt_env_get: (key) => {
        const name = ny.valueToString(memoryRef, key);
        const env = globalThis.__nyWebEnv ||= (() => {
          const out = Object.assign({}, globalThis.__nyWebMetaEnv || {});
          for (const item of (new URLSearchParams(location.search).get("env") || "").split(";")) {
            const at = item.indexOf("=");
            if (at > 0) out[item.slice(0, at)] = item.slice(at + 1);
          }
          return out;
        })();
        return Object.prototype.hasOwnProperty.call(env, name) ? ny.string(memoryRef, String(env[name])) : 0n;
      },
      rt_getcwd: (buffer, size) => {
        const p = ny.ptr(buffer);
        const n = ny.int(size);
        if (!p || n <= 1) return -1n;
        const bytes = enc.encode("/\0");
        if (bytes.length > n) return -1n;
        ny.u8(memoryRef).set(bytes, p);
        return ny.tag(1);
      },
      rt_access: (path, mode = 0n) => {
        const logical = assetPath(runtimeText(path));
        const exists = virtualBytes(logical) !== null || virtualDirectoryExists(logical);
        return ny.tag(exists ? 0 : -2);
      },
      rt_is_dir: (path) => {
        const logical = assetPath(runtimeText(path));
        return virtualDirectoryExists(logical) ? ny.tag(0) : ny.tag(-2);
      },
      rt_getpid: () => ny.tag(1),
      rt_getuid: () => ny.tag(1000),
      rt_argv_get: (index) => {
        const args = refreshRunArgv(meta);
        const i = ny.int(index);
        return i >= 0 && i < args.length ? ny.string(memoryRef, args[i]) : 0n;
      },
      rt_argvp: () => 0n,
      rt_args_raw: () => {
        const args = refreshRunArgv(meta);
        const out = ny.list(memoryRef, args.length);
        args.forEach((arg, i) => ny.listSet(memoryRef, out, ny.tag(i), ny.string(memoryRef, arg)));
        ny.listSetLen(memoryRef, out, args.length);
        return out;
      },
      rt_len_strict: rawLen,
      rt_any_lt: (a, b) => BigInt(orderedValue(a) < orderedValue(b)),
      // Integer operands stay tagged and retain all 63 bits. Mixed pairs
      // produce a boxed float, as in the native runtime.
      rt_any_min: (a, b) => ny.isFloat(memoryRef, a) || ny.isFloat(memoryRef, b)
        ? ny.fltFromNumber(memoryRef, Math.min(Number(orderedValue(a)), Number(orderedValue(b)))) : orderedValue(b) < orderedValue(a) ? b : a,
      rt_any_max: (a, b) => ny.isFloat(memoryRef, a) || ny.isFloat(memoryRef, b)
        ? ny.fltFromNumber(memoryRef, Math.max(Number(orderedValue(a)), Number(orderedValue(b)))) : orderedValue(b) > orderedValue(a) ? b : a,
      rt_any_le: (a, b) => BigInt(orderedValue(a) <= orderedValue(b)),
      rt_any_eq: (left, right) => ny.bool(ny.equal(memoryRef, left, right)),
      rt_any_add: (left, right) => {
        const leftTag = ny.tagof(memoryRef, left);
        const rightTag = ny.tagof(memoryRef, right);
        if (leftTag === 120n || leftTag === 121n || rightTag === 120n || rightTag === 121n) {
          return ny.string(memoryRef, ny.valueToString(memoryRef, left) + ny.valueToString(memoryRef, right));
        }
        const asFloat = ny.isFloat(memoryRef, left) || ny.isFloat(memoryRef, right);
        return ny.numericResult(memoryRef,
          ny.numeric(memoryRef, left) + ny.numeric(memoryRef, right), asFloat);
      },
      rt_any_sub: (left, right) => {
        const asFloat = ny.isFloat(memoryRef, left) || ny.isFloat(memoryRef, right);
        return ny.numericResult(memoryRef, ny.numeric(memoryRef, left) - ny.numeric(memoryRef, right), asFloat);
      },
      rt_any_mul: (left, right) => {
        const asFloat = ny.isFloat(memoryRef, left) || ny.isFloat(memoryRef, right);
        return ny.numericResult(memoryRef, ny.numeric(memoryRef, left) * ny.numeric(memoryRef, right), asFloat);
      },
      rt_any_div: (left, right) => {
        const asFloat = ny.isFloat(memoryRef, left) || ny.isFloat(memoryRef, right);
        const rhs = ny.numeric(memoryRef, right);
        if (!asFloat && rhs === 0) return BigInt.asIntN(64, 0n);
        return ny.numericResult(memoryRef, ny.numeric(memoryRef, left) / rhs, asFloat);
      },
      rt_f64_max: (a, b) => Math.max(Number(a), Number(b)),
      // Native rt_len returns a raw count (core.c), and compiled code
      // compares and indexes with it directly. A tagged result made every
      // empty list look like one element: _cpu_sync_scissor then read a
      // missing clip rect and zeroed the clip, hiding every rect fill.
      rt_len: rawLen,
      rt_dict_new_raw: newWebDict,
      rt_dict_new_internal_raw: newWebDict,
      rt_dict_get_str_raw: (dict, key, fallback = 0n) => {
        const dp = typeof dict === "bigint" ? Number(dict) : Number(dict || 0);
        const table = globalThis.__nyWebDicts[dp];
        if (!table) return fallback;
        const k = fastDictKey(key);
        const has = table.has(k);
        const canonKp = typeof k === "string" ? canonicalKeyPtr(key, k) : 0;
        if (has) {
          const hitVal = table.get(k);
          if (canonKp) cacheDictHit(dp, canonKp, hashDictKey(k), hitVal, true, k);
          return hitVal;
        }
        if (canonKp) cacheDictHit(dp, canonKp, hashDictKey(k), 0n, false, k);
        return fallback;
      },
      rt_dict_get_raw: (dict, key, fallback = 0n) => {
        const p = ny.ptr(dict);
        const table = globalThis.__nyWebDicts[p];
        if (table) {
          const k = webDictKey(key);
          const has = table.has(k);
          const res = has ? table.get(k) : fallback;
          const kp = typeof k === "string" ? canonicalKeyPtr(key, k) : 0;
          if (kp) cacheDictHit(p, kp, hashDictKey(k), res, has, k);
          return res;
        }
        const tbuf = ny.getTbuf(memoryRef, p);
        if (tbuf) {
          const count = ny.tbufSyncCount(memoryRef, tbuf);
          const k = webDictKey(key);
          const i = typeof k === "number" ? k : Number(runtimeAnyToI64(key));
          const at = i < 0 ? count + i : i;
          if (at < 0 || at >= count) return fallback;
          const found = tbufReadValue(tbuf, at);
          return found === null ? fallback : found;
        }
        return fallback;
      },
      rt_dict_delete_raw: (dict, key) => {
        const dp = ny.ptr(dict);
        const table = globalThis.__nyWebDicts[dp];
        if (table) {
          const k = webDictKey(key);
          if (table.delete(k)) { syncDictSize(dp, table.size); bumpDictKeyGen(dp, hashDictKey(k)); }
        }
        return dict;
      },
      rt_dict_delete_str_raw: (dict, key) => {
        const dp = ny.ptr(dict);
        const table = globalThis.__nyWebDicts[dp];
        if (table) {
          const k = webDictKey(key);
          if (table.delete(k)) { syncDictSize(dp, table.size); bumpDictKeyGen(dp, hashDictKey(k)); }
        }
        return dict;
      },
      rt_dict_clone_raw: (dict) => {
        const source = globalThis.__nyWebDicts[ny.ptr(dict)];
        if (!source) return dict;
        const out = newWebDict();
        const op = ny.ptr(out);
        const table = globalThis.__nyWebDicts[op];
        for (const [k, v] of source) table.set(k, v);
        syncDictSize(op, table.size);
        return out;
      },
      rt_dict_keys_raw: (dict) => {
        const table = globalThis.__nyWebDicts[ny.ptr(dict)];
        if (!table) return newWebTbufFromValues([], 24);
        return newWebTbufFromValues([...table.keys()].map(webDictKeyWord), 24);
      },
      rt_dict_values_raw: (dict) => {
        const table = globalThis.__nyWebDicts[ny.ptr(dict)];
        if (!table) return newWebTbufFromValues([], 24);
        return newWebTbufFromValues([...table.values()], 24);
      },
      rt_dict_items_raw: (dict) => {
        const table = globalThis.__nyWebDicts[ny.ptr(dict)];
        if (!table) return newWebTbufFromValues([], 8);
        const pairs = [];
        for (const [k, v] of table) {
          pairs.push(newWebTbufFromValues([webDictKeyWord(k), v], 24));
        }
        return newWebTbufFromValues(pairs, 8);
      },
      rt_contains_raw: (container, item) => {
        const dp = ny.ptr(container);
        const table = globalThis.__nyWebDicts[dp];
        if (table) {
          const k = webDictKey(item);
          const has = table.has(k);
          const kp = typeof k === "string" ? canonicalKeyPtr(item, k) : 0;
          if (kp) cacheDictHit(dp, kp, hashDictKey(k), has ? table.get(k) : 0n, has, k);
          return ny.bool(has);
        }
        return containsRaw(container, item);
      },
      __unused_contains_raw: (container, item) => {
        const table = globalThis.__nyWebDicts[ny.ptr(container)];
        if (table) return ny.bool(table.has(webDictKey(item)));
        const tag = ny.tagof(memoryRef, container);
        if (tag === 120n || tag === 121n)
          return ny.bool(ny.text(memoryRef, container, 0).includes(ny.valueToString(memoryRef, item)));
        const tbuf = globalThis.__nyWebTbufs[ny.ptr(container)];
        if (tbuf) {
          const count = ny.tbufSyncCount(memoryRef, tbuf);
          for (let i = 0; i < count; i++) {
            const v = tbufReadValue(tbuf, i);
            if (v !== null && ny.equal(memoryRef, v, item)) return NY_TRUE;
          }
        }
        return NY_FALSE;
      },
      rt_contains_raw_int_key: (container, key) =>
        ny.bool(globalThis.__nyWebDicts[ny.ptr(container)]?.has(webDictKey((key << 1n) | 1n))),
      rt_contains_tagged_key: (container, key) => {
        const table = globalThis.__nyWebDicts[ny.ptr(container)];
        if (table) return ny.bool(table.has(webDictKey(key)));
        // Lists, tuples and strings take the generic membership path.
        return containsRaw(container, key);
      },
      rt_dict_clear_raw: (dict) => {
        const dp = ny.ptr(dict);
        const table = globalThis.__nyWebDicts[dp];
        if (table) { table.clear(); syncDictSize(dp, 0); bumpDictGen(dp); }
        return dict;
      },
      rt_dict_merge_raw: (dict, other) => {
        const dp = ny.ptr(dict);
        const target = globalThis.__nyWebDicts[dp];
        const source = globalThis.__nyWebDicts[ny.ptr(other)];
        if (target && source) {
          for (const [k, v] of source) { ny.pinYoung(memoryRef, v, dp); target.set(k, v); }
          syncDictSize(dp, target.size);
          bumpDictGen(dp);
        }
        return dict;
      },
      rt_native_dict_set_str_compact: (dict, key, value) => {
        const handle = ny.ptr(dict);
        const table = globalThis.__nyWebDicts[handle];
        if (!table) return dict;
        setDictEntry(handle, table, key, fastDictKey(key), value);
        return dict;
      },
      rt_native_dict_set_nir_i64: (dict, key, value) => {
        const handle = ny.ptr(dict);
        const table = globalThis.__nyWebDicts[handle];
        if (!table) return dict;
        setDictEntry(handle, table, key, webDictKey(key), value);
        return dict;
      },
      rt_native_dict_set_nir_i64_raw_int: (dict, key, value) => {
        const handle = ny.ptr(dict);
        const table = globalThis.__nyWebDicts[handle];
        if (!table) return dict;
        setDictEntry(handle, table, key, webDictKey(key), BigInt.asIntN(64, (value << 1n) | 1n));
        return dict;
      },
      rt_native_dict_set_nir_i64_raw_int_key: (dict, key, value) => {
        const handle = ny.ptr(dict);
        const table = globalThis.__nyWebDicts[handle];
        if (!table) return dict;
        const k = BigInt.asIntN(64, BigInt(key || 0));
        setDictEntry(handle, table, 0n, (k & 1n) === 1n ? k >> 1n : k, ny.tag(ny.int(value)));
        return dict;
      },
      rt_tbuf_register_static_handle: (value) => {
        registerWebTbuf(value);
        return BigInt.asIntN(64, BigInt(value || 0));
      },
      rt_tbuf_clone_raw: (buffer) => {
        const source = ny.getTbuf(memoryRef, ny.ptr(buffer));
        if (!source) return 0n;
        const count = ny.tbufSyncCount(memoryRef, source);
        const stride = source.stride || 8;
        const capacity = Math.max(8, source.capacity || 0, count);
        const entry = ny.tbufAlloc(memoryRef, count, capacity, stride, source.values.slice(0, count), source.isTuple);
        const copySlots = Math.min(source.memCapacity || 0, capacity);
        if (copySlots > 0) {
          const bytes = ny.u8(memoryRef);
          bytes.set(bytes.slice(source.ptr, source.ptr + copySlots * stride), entry.ptr);
        }
        return BigInt(entry.ptr);
      },
      rt_tbuf_new_raw: (count = 0n, elemSize = 8n) => {
        const n = Math.max(0, Number(count));
        const stride = Math.max(1, Number(elemSize));
        return BigInt(ny.tbufAlloc(memoryRef, n, Math.max(8, n), stride, Array(n).fill(0n)).ptr);
      },
      rt_list_new_raw: (capacity = 0n) => {
        const cap = Math.max(8, Number(BigInt.asIntN(64, BigInt(capacity || 0))));  // raw count
        return BigInt(ny.tbufAlloc(memoryRef, 0, cap, 8, []).ptr);
      },
      rt_list_new_sized_uninit: (n = 0n) => {
        const count = Math.max(0, ny.int(n));
        return BigInt(ny.tbufAlloc(memoryRef, count, Math.max(8, count), 8, Array(count).fill(0n)).ptr);
      },
      rt_tbuf_len_raw: (buffer) => {
        const table = ny.getTbuf(memoryRef, ny.ptr(buffer));
        return BigInt(table ? ny.tbufSyncCount(memoryRef, table) : 0);
      },
      rt_value_get_index_raw: (value, index, fallback = 0n) => {
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        const v = BigInt.asIntN(64, BigInt(value || 0));
        const tag = ny.tagof(memoryRef, v);
        if (tag === 120n || tag === 121n) {
          const bytes = enc.encode(ny.text(memoryRef, v, 0));
          const at = i < 0 ? bytes.length + i : i;
          if (at < 0 || at >= bytes.length) return fallback;
          let end = at + 1;
          while (end < bytes.length && (bytes[end] & 0xc0) === 0x80) end++;
          let start = at;
          while (start > 0 && (bytes[start] & 0xc0) === 0x80) start--;
          return ny.string(memoryRef, dec.decode(bytes.subarray(start, end)));
        }
        const table = ny.getTbuf(memoryRef, ny.ptr(v));
        if (table) {
          const at = i < 0 ? ny.tbufSyncCount(memoryRef, table) + i : i;
          const found = tbufReadValue(table, at);
          return found === null ? fallback : found;
        }
        return ny.listGet(memoryRef, v, ny.tag(i), fallback);
      },
      rt_tbuf_append_tagged: (buffer, value) => {
        const p = ny.ptr(buffer);
        const table = ny.getTbuf(memoryRef, p);
        if (!table) return buffer;
        const at = ny.tbufSyncCount(memoryRef, table);
        table.count = at + 1;
        const out = ensureTbufCapacity(buffer, table, table.count);
        ny.tbufWriteCount(memoryRef, table);
        tbufWriteValue(ny.ptr(out), table, at, value);
        return out;
      },
      rt_tbuf_append_raw: (buffer, value) => {
        const p = ny.ptr(buffer);
        const table = ny.getTbuf(memoryRef, p);
        if (!table) return buffer;
        const at = ny.tbufSyncCount(memoryRef, table);
        table.count = at + 1;
        const out = ensureTbufCapacity(buffer, table, table.count);
        ny.tbufWriteCount(memoryRef, table);
        tbufWriteValue(ny.ptr(out), table, at, value, true);
        return out;
      },
      rt_tbuf_append_i64_raw: (buffer, value) => {
        const p = ny.ptr(buffer);
        const table = ny.getTbuf(memoryRef, p);
        if (!table) return buffer;
        const at = ny.tbufSyncCount(memoryRef, table);
        table.count = at + 1;
        const out = ensureTbufCapacity(buffer, table, table.count);
        ny.tbufWriteCount(memoryRef, table);
        tbufWriteValue(ny.ptr(out), table, at, BigInt.asIntN(64, BigInt(value || 0)), true);
        return out;
      },
      rt_tbuf_set_i64_raw: (buffer, index, value) => {
        const p = ny.ptr(buffer);
        const table = ny.getTbuf(memoryRef, p);
        if (!table) return buffer;
        const count = ny.tbufSyncCount(memoryRef, table);
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        if (i < 0 || i >= (table.capacity || count)) return buffer;
        tbufWriteValue(table.ptr, table, i, BigInt(value || 0), true);
        if (i >= count) {
          table.count = i + 1;
          ny.tbufWriteCount(memoryRef, table);
        }
        return buffer;
      },
      rt_tbuf_set_tagged: (buffer, index, value) => {
        const p = ny.ptr(buffer);
        const table = ny.getTbuf(memoryRef, p);
        if (!table) return buffer;
        const count = ny.tbufSyncCount(memoryRef, table);
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        if (i < 0 || i >= (table.capacity || count)) return buffer;
        tbufWriteValue(table.ptr, table, i, value);
        if (i >= count) {
          table.count = i + 1;
          ny.tbufWriteCount(memoryRef, table);
        }
        return buffer;
      },
      rt_tbuf_index_any_raw: (buffer, index) => {
        const table = ny.getTbuf(memoryRef, ny.ptr(buffer));
        if (!table) return 0n;
        const i = Number(index);
        const found = tbufReadValue(table, i);
        return found === null ? 0n : found;
      },
      rt_tbuf_get: (buffer, index, fallback = 0n) => {
        const table = ny.getTbuf(memoryRef, ny.ptr(buffer));
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        if (!table) return fallback;
        const count = ny.tbufSyncCount(memoryRef, table);
        const found = tbufReadRawValue(table, i < 0 ? count + i : i);
        return found === null ? fallback : found;
      },
      rt_tbuf_get_any: (buffer, index, fallback = 0n) => {
        const table = ny.getTbuf(memoryRef, ny.ptr(buffer));
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        if (!table) return fallback;
        const count = ny.tbufSyncCount(memoryRef, table);
        const found = tbufReadValue(table, i < 0 ? count + i : i);
        return found === null ? fallback : found;
      },
      rt_tbuf_index_read_raw: (buffer, index, fallback = 0n) => {
        const table = ny.getTbuf(memoryRef, ny.ptr(buffer));
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        if (!table) return fallback;
        const count = ny.tbufSyncCount(memoryRef, table);
        const found = tbufReadRawValue(table, i < 0 ? count + i : i);
        return found === null ? fallback : found;
      },
      rt_tbuf_index_any_f64: (buffer, index) => {
        const table = ny.getTbuf(memoryRef, ny.ptr(buffer));
        if (!table) return 0;
        const i = Number(index);
        if (i < 0 || i >= ny.tbufSyncCount(memoryRef, table)) return 0;
        const stride = table.stride || 8;
        if (i < (table.memCapacity || 0)) {
          const dv = ny.dv(memoryRef);
          const base = table.ptr + i * stride;
          if (stride >= 24) {
            const tag = dv.getInt32(base + 16, true);
            const tagHi = dv.getInt32(base + 20, true);
            if (tagHi === 0 && tag === 110) {
              const rawLo = dv.getInt32(base, true);
              const rawHi = dv.getInt32(base + 4, true);
              if (rawHi === 0 && rawLo > 8 && rawLo < dv.byteLength && (rawLo & 7) === 0 &&
                  ny.isManagedObject(memoryRef, rawLo) && dv.getInt32(rawLo - 8, true) === 110) {
                return dv.getFloat64(rawLo, true);
              }
              return dv.getFloat64(base, true);
            }
            if (tagHi === 0 && (tag === 1 || tag === 3)) return Number(dv.getBigInt64(base, true));
            const found = tbufReadValue(table, i);
            return found === null ? 0 : Number(ny.numeric(memoryRef, found));
          }
          const lo = dv.getInt32(base, true);
          const hi = dv.getInt32(base + 4, true);
          if (hi === 0 && (lo & 1) === 0 && lo >= 4096 && lo < dv.byteLength &&
              ny.isManagedObject(memoryRef, lo) && dv.getInt32(lo - 8, true) === 110) {
            return dv.getFloat64(lo, true);
          }
          return hi === 0 ? (lo >>> 0) : Number(dv.getBigInt64(base, true));
        }
        const found = tbufReadValue(table, i);
        return found === null ? 0 : Number(ny.numeric(memoryRef, found));
      },
      rt_tbuf_extend: (buffer, other) => {
        const destination = ny.getTbuf(memoryRef, ny.ptr(buffer));
        const source = ny.getTbuf(memoryRef, ny.ptr(other));
        let out = buffer;
        if (destination && source) {
          const dstCount = ny.tbufSyncCount(memoryRef, destination);
          const srcCount = ny.tbufSyncCount(memoryRef, source);
          out = ensureTbufCapacity(out, destination, dstCount + srcCount);
          const outPtr = ny.ptr(out);
          for (let i = 0; i < srcCount; i++) {
            const value = tbufReadValue(source, i);
            const at = destination.count++;
            tbufWriteValue(outPtr, destination, at, value === null ? 0n : value);
          }
          ny.tbufWriteCount(memoryRef, destination);
        }
        return out;
      },
      __access: (path) => virtualBytes(virtualPath(path)) || virtualDirectory(virtualPath(path)).length ? ny.tag(0) : ny.tag(-2),
      __open: (path, flags = 0n) => {
        const logical = virtualPath(path);
        const rawFlags = ny.int(flags);
        const writable = (rawFlags & 3) !== 0;
        let bytes = virtualBytes(logical);
        if (!bytes && !(rawFlags & 64)) return ny.tag(-2);
        if (!bytes) bytes = new Uint8Array(0);
        else bytes = new Uint8Array(bytes);
        if ((rawFlags & 512) !== 0 && writable) bytes = new Uint8Array(0);
        const fd = nextVirtualFd++;
        virtualFiles.set(fd, { path: logical, bytes, offset: (rawFlags & 1024) ? bytes.length : 0, writable });
        return ny.tag(fd);
      },
      rt_open_raw: (path, flags = 0n, _mode = 0n) => {
        const logical = assetPath(runtimeCString(path));
        const rawFlags = Number(BigInt.asIntN(64, BigInt(flags || 0)));
        const writable = (rawFlags & 3) !== 0;
        let bytes = virtualBytes(logical);
        if (!bytes && !(rawFlags & 64)) return -2n;
        if (!bytes) bytes = new Uint8Array(0);
        else bytes = new Uint8Array(bytes);
        if ((rawFlags & 512) !== 0 && writable) bytes = new Uint8Array(0);
        const fd = nextVirtualFd++;
        virtualFiles.set(fd, { path: logical, bytes, offset: (rawFlags & 1024) ? bytes.length : 0, writable });
        return BigInt(fd);
      },
      rt_file_exists_raw: (path) => {
        const logical = assetPath(runtimeCString(path));
        const exists = virtualBytes(logical) !== null || virtualDirectoryExists(logical);
        canvas.dataset.vfsExists = exists ? "1" : "0";
        return exists ? 1n : 0n;
      },
      __read_off: (fd, ptr, len, off = 0n) => virtualRead(fd, ptr, len, off),
      rt_read_off_raw: (fd, ptr, len, off = 0n) => {
        const handle = virtualFiles.get(Number(BigInt.asIntN(64, BigInt(fd || 0))));
        if (!handle) return -9n;
        const start = Math.max(0, handle.offset);
        const count = Math.max(0, Math.min(Number(BigInt.asIntN(64, BigInt(len || 0))), handle.bytes.length - start));
        const dest = ny.ptr(ptr) + Math.max(0, Number(BigInt.asIntN(64, BigInt(off || 0))));
        const mem = ny.u8(memoryRef);
        if (dest < 0 || dest + count > mem.byteLength) return -14n;
        mem.set(handle.bytes.subarray(start, start + count), dest);
        handle.offset = start + count;
        return BigInt(count);
      },
      rt_write_off_raw: virtualWriteRaw,
      __write_off: (fd, ptr, len, off = 0n) => virtualWrite(fd, ptr, len, off),
      __close: (fd) => virtualFiles.delete(ny.int(fd)) ? ny.tag(0) : ny.tag(-9),
      rt_close_raw: (fd) => virtualFiles.delete(Number(BigInt.asIntN(64, BigInt(fd || 0)))) ? 0n : -9n,
      __unlink: (path) => {
        const logical = virtualPath(path);
        if (storedBytes(logical) == null) return ny.tag(-2);
        removePersisted(logical);
        return ny.tag(0);
      },
      rt_unlink: (path) => {
        const logical = assetPath(runtimeCString(path));
        if (storedBytes(logical) == null) {
          canvas.dataset.vfsRemoved = "0";
          return ny.tag(-2);
        }
        removePersisted(logical);
        canvas.dataset.vfsRemoved = "1";
        return ny.tag(0);
      },
      __rename: (oldPath, newPath) => {
        const oldName = virtualPath(oldPath);
        const newName = virtualPath(newPath);
        const bytes = storedBytes(oldName);
        if (!bytes) return ny.tag(-2);
        if (!persistBytes(newName, bytes)) return ny.tag(-5);
        removePersisted(oldName);
        return ny.tag(0);
      },
      __mkdir: (path) => {
        const logical = virtualPath(path).replace(/^\/+|\/+$/g, "");
        if (!logical || virtualDirectoryExists(logical)) return ny.tag(-17);
        const slash = logical.lastIndexOf("/");
        const parent = slash > 0 ? logical.slice(0, slash) : ".";
        if (!virtualDirectoryExists(parent) || !persistDir(logical)) return ny.tag(-2);
        return ny.tag(0);
      },
      rt_mkdir: (path) => {
        const logical = assetPath(runtimeText(path)).replace(/^\/+|\/+$/g, "");
        if (!logical || virtualDirectoryExists(logical)) return ny.tag(-17);
        const slash = logical.lastIndexOf("/");
        const parent = slash > 0 ? logical.slice(0, slash) : ".";
        return ny.tag(virtualDirectoryExists(parent) && persistDir(logical) ? 0 : -2);
      },
      __rmdir: (path) => {
        const logical = virtualPath(path).replace(/^\/+|\/+$/g, "");
        if (!logical || !storedDir(logical)) return ny.tag(-2);
        if (virtualDirectory(logical).length) return ny.tag(-39);
        return removePersistedDir(logical) ? ny.tag(0) : ny.tag(-5);
      },
      rt_rmdir: (path) => {
        const logical = assetPath(runtimeText(path)).replace(/^\/+|\/+$/g, "");
        if (!logical || !storedDir(logical)) return ny.tag(-2);
        if (virtualDirectory(logical).length) return ny.tag(-39);
        return removePersistedDir(logical) ? ny.tag(0) : ny.tag(-5);
      },
      __is_dir: (path) => ny.tag(virtualDirectoryExists(virtualPath(path)) ? 1 : 0),
      rt_is_dir: (path) => {
        const logical = assetPath(runtimeText(path));
        const ok=virtualDirectoryExists(logical);
        return ok ? 1n : 0n;
      },
      __dir_open: (path) => {
        const logical = virtualPath(path);
        if (!virtualDirectoryExists(logical)) return 0n;
        const names = virtualDirectory(logical);
        const fd = nextVirtualFd++;
        virtualFiles.set(fd, { path: logical, entries: names, index: 0, directory: true, writable: false });
        return ny.tag(fd);
      },
      __dir_read: (fd) => {
        const handle = virtualFiles.get(ny.int(fd));
        if (!handle || !handle.directory || handle.index >= handle.entries.length) return 0n;
        const out = handle.entries[handle.index++];
        return ny.string(memoryRef, out);
      },
      __dir_close: (fd) => virtualFiles.delete(ny.int(fd)) ? ny.tag(0) : ny.tag(-9),
      rt_dir_open: (path) => {
        const logical = assetPath(runtimeText(path));
        if (!virtualDirectoryExists(logical)) return 0n;
        const fd = nextVirtualFd;
        nextVirtualFd += 8;
        virtualFiles.set(fd, { path: logical, entries: virtualDirectory(logical), index: 0, directory: true, writable: false });
        return BigInt(fd);
      },
      rt_dir_read: (fd) => {
        const raw = BigInt.asIntN(64, BigInt(fd || 0));
        const fdNum = Number((raw & 1n) === 1n ? raw >> 1n : raw);
        const handle = virtualFiles.get(fdNum);
        if (!handle || !handle.directory || handle.index >= handle.entries.length) return 0n;
        const out = handle.entries[handle.index++];
        return ny.string(memoryRef, out);
      },
      rt_dir_close: (fd) => {
        const raw = BigInt.asIntN(64, BigInt(fd || 0));
        const fdNum = Number((raw & 1n) === 1n ? raw >> 1n : raw);
        return virtualFiles.delete(fdNum) ? ny.tag(0) : -1n;
      },
      rt_bounds_check: (offset, len) => {
        const o = BigInt.asUintN(64, BigInt(offset || 0));
        const n = BigInt.asUintN(64, BigInt(len || 0));
        if (o >= n) throw new Error("Ny wasm panic: err.index: index_read out of range");
        return 0n;
      },
      rt_bigfloat_to_str: (value) => ny.string(memoryRef, ny.valueToString(memoryRef, value)),
      rt_clone_raw: (value) => {
        const p = ny.ptr(value);
        const table = ny.getTbuf(memoryRef, p);
        if (table) {
          const count = ny.tbufSyncCount(memoryRef, table);
          const stride = table.stride || 8;
          const capacity = Math.max(8, table.capacity || 0, count);
          const entry = ny.tbufAlloc(memoryRef, count, capacity, stride, table.values.slice(0, count), table.isTuple);
          for (let i = 0; i < count; i++) {
            const v = tbufReadValue(table, i);
            tbufWriteValue(entry.ptr, entry, i, v === null ? 0n : v);
          }
          return BigInt(entry.ptr);
        }
        const dict = globalThis.__nyWebDicts[p];
        if (dict) {
          const out = newWebDict();
          const op = ny.ptr(out);
          const copy = globalThis.__nyWebDicts[op];
          for (const [k, v] of dict) copy.set(k, v);
          syncDictSize(op, copy.size);
          return out;
        }
        const tag = ny.tagof(memoryRef, value);
        if (tag === 122n) {
          const n = Number(ny.readI64(memoryRef, p - 16) >> 1n);
          const outP = ny.alloc(memoryRef, n + 16) + 16;
          ny.writeI64(memoryRef, outP - 16, ny.tag(n));
          ny.writeI64(memoryRef, outP - 8, 122n);
          ny.u8(memoryRef).set(ny.u8(memoryRef).slice(p, p + n), outP);
          ny.markObject(memoryRef, outP);
          return BigInt(outP);
        }
        return value;
      },
      rt_list_as_tuple: (lst) => {
        const table = ny.getTbuf(memoryRef, ny.ptr(lst));
        if (table) { table.isTuple = true; ny.tbufWriteHeader(memoryRef, table); }
        return lst;
      },
      rt_poll_key: () => ny.tag(0),
      rt_ptr_key: (ptr) => {
        const x = BigInt.asUintN(64, BigInt(ptr || 0));
        return ny.string(memoryRef, "0x" + x.toString(16).padStart(16, "0"));
      },
      rt_range_new_raw: (start, stop, step) => {
        let st = BigInt.asIntN(64, BigInt(start || 0));
        let sp = BigInt.asIntN(64, BigInt(stop || 0));
        let stepV = BigInt.asIntN(64, BigInt(step || 0));
        if (stepV === 0n) stepV = 1n;
        const base = ny.alloc(memoryRef, 32) + 8;
        ny.writeI64(memoryRef, base - 8, 106n);
        ny.writeI64(memoryRef, base, st);
        ny.writeI64(memoryRef, base + 8, sp);
        ny.writeI64(memoryRef, base + 16, stepV);
        ny.markObject(memoryRef, base);
        globalThis.__nyWebRanges ||= new Map();
        globalThis.__nyWebRanges.set(base, { start: st, stop: sp, step: stepV });
        return BigInt(base);
      },
      rt_range_len_raw: (range) => {
        const p = ny.ptr(range);
        const r = globalThis.__nyWebRanges && globalThis.__nyWebRanges.get(p);
        if (!r) return 0n;
        if (r.step > 0n) return r.start >= r.stop ? 0n : ((r.stop - r.start - 1n) / r.step) + 1n;
        if (r.step < 0n) return r.start <= r.stop ? 0n : ((r.start - r.stop - 1n) / -r.step) + 1n;
        return 0n;
      },
      rt_range_index_read_raw: (range, index) => {
        const p = ny.ptr(range);
        const r = globalThis.__nyWebRanges && globalThis.__nyWebRanges.get(p);
        if (!r) return 0n;
        let i = BigInt.asIntN(64, BigInt(index || 0));
        const count = (r.step > 0n) ? (r.start >= r.stop ? 0n : ((r.stop - r.start - 1n) / r.step) + 1n)
          : (r.step < 0n ? (r.start <= r.stop ? 0n : ((r.start - r.stop - 1n) / -r.step) + 1n) : 0n);
        if (i < 0n && i >= -count) i += count;
        if (i < 0n || i >= count) throw new Error("Ny wasm panic: err.index: index_read out of range");
        return r.start + i * r.step;
      },
      rt_rename_raw: (oldPath, newPath) => {
        const oldName = assetPath(runtimeCString(oldPath));
        const newName = assetPath(runtimeCString(newPath));
        const bytes = storedBytes(oldName);
        if (!bytes) return -2n;
        if (!persistBytes(newName, bytes)) return -5n;
        removePersisted(oldName);
        return 0n;
      },
      rt_save_tga_rgba: () => ny.tag(-22),
      rt_sort_list: (lst) => {
        const p = ny.ptr(lst);
        const table = ny.getTbuf(memoryRef, p);
        if (table) {
          const values = [];
          const count = ny.tbufSyncCount(memoryRef, table);
          for (let i = 0; i < count; i++) {
            const v = tbufReadValue(table, i);
            values.push(v === null ? 0n : v);
          }
          values.sort((a, b) => {
            const ta = ny.tagof(memoryRef, a), tb = ny.tagof(memoryRef, b);
            if (ta === 120n || ta === 121n || tb === 120n || tb === 121n)
              return ny.text(memoryRef, a, 0).localeCompare(ny.text(memoryRef, b, 0));
            const na = Number(ny.numeric(memoryRef, a)), nb = Number(ny.numeric(memoryRef, b));
            return na - nb;
          });
          for (let i = 0; i < values.length; i++) tbufWriteValue(table.ptr, table, i, values[i]);
          return lst;
        }
        return lst;
      },
      rt_spawn_pipe: () => ny.tag(-1),
      rt_spawn_wait: () => ny.tag(-1),
      rt_str_chr_raw: (code) => {
        const c = BigInt.asIntN(64, BigInt(code || 0));
        if (c < 0n || c > 0x10ffffn) return ny.string(memoryRef, "");
        return ny.string(memoryRef, String.fromCodePoint(Number(c)));
      },
      rt_tbuf_new_typed_raw: (count = 0n, elemSize = 8n) => {
        const n = Math.max(0, Number(count));
        const stride = Math.max(1, Number(elemSize));
        return BigInt(ny.tbufAlloc(memoryRef, n, Math.max(8, n), stride, Array(n).fill(0n)).ptr);
      },
      rt_tbuf_pop_any: (buffer) => {
        const table = ny.getTbuf(memoryRef, ny.ptr(buffer));
        if (!table) return 0n;
        const count = ny.tbufSyncCount(memoryRef, table);
        if (count <= 0) return 0n;
        const value = tbufReadValue(table, count - 1);
        table.count = count - 1;
        table.values.length = Math.min(table.values.length, table.count);
        if (table.count < (table.memCapacity || 0)) {
          const stride = table.stride || 8;
          ny.writeI64(memoryRef, table.ptr + table.count * stride, 0n);
        }
        ny.tbufWriteCount(memoryRef, table);
        return value === null ? 0n : value;
      },
      rt_tbuf_pop_raw: (buffer) => {
        const table = ny.getTbuf(memoryRef, ny.ptr(buffer));
        if (!table) return 0n;
        const count = ny.tbufSyncCount(memoryRef, table);
        if (count <= 0) return 0n;
        const value = tbufReadRawValue(table, count - 1);
        table.count = count - 1;
        table.values.length = Math.min(table.values.length, table.count);
        if (table.count < (table.memCapacity || 0)) {
          const stride = table.stride || 8;
          ny.writeI64(memoryRef, table.ptr + table.count * stride, 0n);
        }
        ny.tbufWriteCount(memoryRef, table);
        return value === null ? 0n : value;
      },
      rt_tbuf_tag: (buffer, index) => {
        const table = ny.getTbuf(memoryRef, ny.ptr(buffer));
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        if (!table || i < 0 || i >= ny.tbufSyncCount(memoryRef, table)) return 0n;
        if ((table.stride || 8) >= 24 && i < (table.memCapacity || 0)) {
          return ny.readI64(memoryRef, table.ptr + i * table.stride + 16);
        }
        return 3n;
      },
      rt_tbuf_to_cstr: (buffer) => ny.string(memoryRef, globalThis.__nyTbufText(buffer)),
      __unused_tbuf_to_cstr: (buffer) => {
        const p = ny.ptr(buffer);
        const table = globalThis.__nyWebTbufs[p];
        if (!table) return ny.string(memoryRef, "");
        const items = [];
        const count = ny.tbufSyncCount(memoryRef, table);
        for (let i = 0; i < count; i++) {
          const v = tbufReadValue(table, i);
          if (v === null) { items.push("0"); continue; }
          const tag = ny.tagof(memoryRef, v);
          if (tag === 120n || tag === 121n) items.push('"' + ny.text(memoryRef, v, 0) + '"');
          else if (v === 0n) items.push("nil");
          else if (v === NY_TRUE) items.push("true");
          else if (v === NY_FALSE) items.push("false");
          else items.push(ny.valueToString(memoryRef, v));
        }
        return ny.string(memoryRef, (table.isTuple ? "(" : "[") + items.join(", ") + (table.isTuple ? ")" : "]"));
      },
      rt_thread_spawn_raw: () => 0n,
      rt_tty_raw_raw: () => 0n,
      rt_tty_sane_fd: () => 0n,
      rt_tty_size: (outPtr) => {
        const p = ny.ptr(outPtr);
        if (p > 0) {
          ny.writeI64(memoryRef, p, ny.tag(24));
          ny.writeI64(memoryRef, p + 8, ny.tag(80));
        }
        return ny.tag(0);
      },
      rt_wait4: () => ny.tag(-1),
      rt_write_fd_raw: (fd, buf, len) => virtualWriteRaw(fd, buf, len, 0n),
      rt_write_off: (fd, buf, len, off) => virtualWrite(fd, buf, len, off),
      rt_dlopen: () => 0n,
      rt_dlsym: () => 0n,
      rt_dlclose: () => 0n,
      rt_ffi_call0: () => 0n,
      rt_ffi_call1: () => 0n,
      rt_store_item_fast_raw: (lst, idx, val) => webListSet(lst, idx, val),
      rt_simd_mat4_mul: (a_lst, b_lst, o_lst) => {
        if (!a_lst || !b_lst || !o_lst) return o_lst;
        const ac = webListLen(a_lst), bc = webListLen(b_lst), oc = webListLen(o_lst);
        if (ac < 16 || bc < 16 || oc < 16) return o_lst;
        const ao = ac === 18 ? 2 : 0, bo = bc === 18 ? 2 : 0, oo = oc === 18 ? 2 : 0;
        const A = new Array(16), B = new Array(16), O = new Array(16);
        for (let i = 0; i < 16; i++) {
          A[i] = ny.numeric(memoryRef, webListGet(a_lst, ny.tag(i + ao), 0n));
          B[i] = ny.numeric(memoryRef, webListGet(b_lst, ny.tag(i + bo), 0n));
        }
        for (let c = 0; c < 4; c++) {
          for (let r = 0; r < 4; r++) {
            let s = 0.0;
            for (let k = 0; k < 4; k++) s += A[k * 4 + r] * B[c * 4 + k];
            O[c * 4 + r] = s;
          }
        }
        for (let i = 0; i < 16; i++) webListSet(o_lst, ny.tag(i + oo), ny.fltFromNumber(memoryRef, O[i]));
        return o_lst;
      },
      rt_simmd_has_feature: () => NY_FALSE,
      rt_simmd_u8x16_cmpeq_mask_ptr: (a, b) => {
        const pa = ny.ptr(a), pb = ny.ptr(b);
        const bytes = ny.u8(memoryRef);
        let mask = 0;
        for (let i = 0; i < 16; i++)
          if ((bytes[pa + i] || 0) === (bytes[pb + i] || 0)) mask |= (1 << i);
        return ny.tag(mask);
      },
      rt_simmd_sha256_blocks: (statePtr, blockPtr, count) => {
        const sp = ny.ptr(statePtr), bp = ny.ptr(blockPtr);
        const n = Number(BigInt.asIntN(64, BigInt(count || 0)));
        const dv = ny.dv(memoryRef);
        const K = [
          0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
          0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
          0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
          0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
          0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
          0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
          0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
          0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
        ];
        const rotr = (x, r) => ((x >>> r) | (x << (32 - r))) >>> 0;
        for (let bi = 0; bi < n; bi++) {
          const base = bp + bi * 64;
          if (base < 0 || base + 64 > ny.u8(memoryRef).length) break;
          const w = new Array(64);
          for (let i = 0; i < 16; i++) w[i] = dv.getUint32(base + i * 4, false);
          for (let i = 16; i < 64; i++) {
            const s0 = (rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3)) >>> 0;
            const s1 = (rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10)) >>> 0;
            w[i] = (w[i - 16] + s0 + w[i - 7] + s1) >>> 0;
          }
          let a = dv.getUint32(sp, true), b = dv.getUint32(sp + 4, true);
          let c = dv.getUint32(sp + 8, true), d = dv.getUint32(sp + 12, true);
          let e = dv.getUint32(sp + 16, true), f = dv.getUint32(sp + 20, true);
          let g = dv.getUint32(sp + 24, true), h = dv.getUint32(sp + 28, true);
          for (let i = 0; i < 64; i++) {
            const S1 = (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) >>> 0;
            const ch = ((e & f) ^ (~e & g)) >>> 0;
            const t1 = (h + S1 + ch + K[i] + w[i]) >>> 0;
            const S0 = (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) >>> 0;
            const maj = ((a & b) ^ (a & c) ^ (b & c)) >>> 0;
            const t2 = (S0 + maj) >>> 0;
            h = g; g = f; f = e; e = (d + t1) >>> 0;
            d = c; c = b; b = a; a = (t1 + t2) >>> 0;
          }
          dv.setUint32(sp, (dv.getUint32(sp, true) + a) >>> 0, true);
          dv.setUint32(sp + 4, (dv.getUint32(sp + 4, true) + b) >>> 0, true);
          dv.setUint32(sp + 8, (dv.getUint32(sp + 8, true) + c) >>> 0, true);
          dv.setUint32(sp + 12, (dv.getUint32(sp + 12, true) + d) >>> 0, true);
          dv.setUint32(sp + 16, (dv.getUint32(sp + 16, true) + e) >>> 0, true);
          dv.setUint32(sp + 20, (dv.getUint32(sp + 20, true) + f) >>> 0, true);
          dv.setUint32(sp + 24, (dv.getUint32(sp + 24, true) + g) >>> 0, true);
          dv.setUint32(sp + 28, (dv.getUint32(sp + 28, true) + h) >>> 0, true);
        }
        return BigInt(n);
      },
      // Clang may lower a variable-width copy to the wasm32 libc ABI.
      memmove: (dst, src, count) => {
        const bytes = ny.u8(memoryRef);
        const p = dst >>> 0, q = src >>> 0, n = count >>> 0;
        if (p + n > bytes.length || q + n > bytes.length)
          throw new WebAssembly.RuntimeError("memmove outside linear memory");
        bytes.copyWithin(p, q, q + n);
        return dst;
      },
      rt_memset: (dst, val, count) => { ny.u8(memoryRef).fill(Number(val) & 255, ny.ptr(dst), ny.ptr(dst) + ny.ptr(count)); return 0n; },
      rt_memcpy: (dst, src, count) => { ny.u8(memoryRef).copyWithin(ny.ptr(dst), ny.ptr(src), ny.ptr(src) + ny.ptr(count)); return 0n; },
      rt_memset_raw: (dst, val, count) => {
        const p = ny.ptr(dst);
        const n = Math.max(0, Number(BigInt.asIntN(64, BigInt(count || 0))));
        if (p > 0 && n > 0) ny.u8(memoryRef).fill(Number(val) & 255, p, p + n);
        return BigInt.asIntN(64, BigInt(dst || 0));
      },
      rt_memcpy_raw: (dst, src, count) => {
        const p = ny.ptr(dst);
        const q = ny.ptr(src);
        const n = Math.max(0, Number(BigInt.asIntN(64, BigInt(count || 0))));
        if (p > 0 && q > 0 && n > 0) {
          const bytes = ny.u8(memoryRef);
          bytes.copyWithin(p, q, q + n);
        }
        return BigInt.asIntN(64, BigInt(dst || 0));
      },
      rt_memcmp_raw: (a, b, count) => {
        const p = ny.ptr(a);
        const q = ny.ptr(b);
        const n = Math.max(0, Number(BigInt.asIntN(64, BigInt(count || 0))));
        const bytes = ny.u8(memoryRef);
        for (let i = 0; i < n; i++) {
          const x = bytes[p + i] || 0;
          const y = bytes[q + i] || 0;
          if (x !== y) return BigInt(x - y);
        }
        return 0n;
      },
      rt_zalloc_raw: size => allocateRaw(Number(size)),
      rt_realloc_raw: (pointer, size) => resizeRaw(pointer, Number(size)),
      rt_load8_idx: (base, idx) => ny.tag(ny.u8(memoryRef)[ny.ptr(base) + ny.int(idx)] || 0),
      rt_store8_idx: (base, idx, val) => {
        ny.u8(memoryRef)[ny.ptr(base) + ny.int(idx)] = ny.int(val) & 255;
        return val;
      },
      rt_store64_idx: (base, idx, val) => { ny.writeI64(memoryRef, ny.ptr(base) + ny.ptr(idx), val); return val; },
      rt_load16_idx: (base, idx) => {
        const x = BigInt.asIntN(64, BigInt(idx || 0));
        const off = Number((x & 1n) === 1n ? x >> 1n : x);
        const p = ny.ptr(base) + off;
        const v = ny.u8(memoryRef)[p] | (ny.u8(memoryRef)[p + 1] << 8);
        return (BigInt(v) << 1n) | 1n;
      },
      rt_load32_idx: (base, idx) => {
        const x = BigInt.asIntN(64, BigInt(idx || 0));
        const off = Number((x & 1n) === 1n ? x >> 1n : x);
        const p = ny.ptr(base) + off;
        const bytes = ny.u8(memoryRef);
        const v = (bytes[p] | (bytes[p + 1] << 8) | (bytes[p + 2] << 16) | (bytes[p + 3] << 24)) >>> 0;
        return (BigInt(v) << 1n) | 1n;
      },
      rt_store16_idx: (base, idx, val) => {
        const x = BigInt.asIntN(64, BigInt(idx || 0));
        const off = Number((x & 1n) === 1n ? x >> 1n : x);
        const p = ny.ptr(base) + off;
        const raw = bigintDecode(val);
        const v = Number(BigInt.asIntN(16, raw));
        const bytes = ny.u8(memoryRef);
        bytes[p] = v & 255;
        bytes[p + 1] = (v >> 8) & 255;
        return val;
      },
      rt_store32_idx: (base, idx, val) => {
        const x = BigInt.asIntN(64, BigInt(idx || 0));
        const off = Number((x & 1n) === 1n ? x >> 1n : x);
        const p = ny.ptr(base) + off;
        const raw = bigintDecode(val);
        const v = Number(BigInt.asUintN(32, raw));
        const bytes = ny.u8(memoryRef);
        bytes[p] = v & 255;
        bytes[p + 1] = (v >>> 8) & 255;
        bytes[p + 2] = (v >>> 16) & 255;
        bytes[p + 3] = (v >>> 24) & 255;
        return val;
      },
      rt_load32_f64: (base, idx) => {
        const x = BigInt.asIntN(64, BigInt(idx || 0));
        const off = Number((x & 1n) === 1n ? x >> 1n : x);
        const p = ny.ptr(base) + off;
        const bytes = ny.u8(memoryRef);
        const bits = (bytes[p] | (bytes[p + 1] << 8) | (bytes[p + 2] << 16) | (bytes[p + 3] << 24)) >>> 0;
        const buf = new ArrayBuffer(4);
        new DataView(buf).setUint32(0, bits, true);
        return new DataView(buf).getFloat32(0, true);
      },
      rt_store32_f64: (base, idx, value) => {
        const x = BigInt.asIntN(64, BigInt(idx || 0));
        const off = Number((x & 1n) === 1n ? x >> 1n : x);
        const p = ny.ptr(base) + off;
        const buf = new ArrayBuffer(4);
        new DataView(buf).setFloat32(0, Number(value), true);
        const bits = new DataView(buf).getUint32(0, true);
        const bytes = ny.u8(memoryRef);
        bytes[p] = bits & 255;
        bytes[p + 1] = (bits >>> 8) & 255;
        bytes[p + 2] = (bits >>> 16) & 255;
        bytes[p + 3] = (bits >>> 24) & 255;
        return (BigInt(bits) << 1n) | 1n;
      },
      rt_list_new: (n) => BigInt(ny.list(memoryRef, ny.int(n))),
      rt_list_set_len: (lst, n) => webListSetLen(lst, n),
      rt_append: (lst, val) => webListAppend(lst, val),
      rt_store_item_fast: (lst, idx, val) => webListSet(lst, idx, val),
      rt_load_item: (lst, idx, fallback = 0n) => webListGetRaw(lst, idx, fallback),
      rt_load_item_fast: (lst, idx, fallback = 0n) => webListGetRaw(lst, idx, fallback),
      rt_load_item_any: (lst, idx, fallback = 0n) => webListGet(lst, idx, fallback),
      rt_list_len: (lst) => BigInt(webListLen(lst)),
      // Raw length (native rt_list_set_len_raw): an odd count is not tagged.
      rt_list_set_len_raw: (lst, n) => {
        const table = ny.getTbuf(memoryRef, ny.ptr(lst));
        const count = Math.max(0, Number(BigInt.asIntN(64, BigInt(n || 0))));
        if (table) {
          table.count = count;
          while (table.values.length < count) table.values.push(0n);
          ny.tbufWriteCount(memoryRef, table);
        } else ny.listSetLen(memoryRef, lst, ny.tag(count));
        return lst;
      },
      rt_store_item: (lst, idx, val) => webListSet(lst, idx, val),
      __load_item_fast: (lst, idx) => webListGetRaw(lst, idx, 0n),
      __store_item_fast: (lst, idx, val) => webListSet(lst, idx, val),
      __list_set_len: (lst, n) => webListSetLen(lst, n),
      rt_range_new: (start = 1n, stop = 1n, step = 3n) => {
        const r = ny.list(memoryRef, 3);
        ny.listSetLen(memoryRef, r, 3);
        ny.listSet(memoryRef, r, ny.tag(0), start);
        ny.listSet(memoryRef, r, ny.tag(1), stop);
        ny.listSet(memoryRef, r, ny.tag(2), step);
        return BigInt(r);
      },
      rt_tagof: (v) => ny.tag(Number(ny.tagof(memoryRef, v))),
      rt_is_ok: (v) => {
        return ny.bool(ny.tagof(memoryRef, v) === 104n);
      },
      rt_is_err: (v) => ny.bool(ny.tagof(memoryRef, v) === 105n),
      rt_unwrap: (v) => ny.readI64(memoryRef, ny.ptr(v)) || v,
      "core.os.file_read": (path) => {
        const requested = ny.text(memoryRef, path, 0);
        const logical = assetPath(requested);
        const bytes = virtualBytes(logical);
        return bytes ? result(104, ny.bytesString(memoryRef, bytes)) : result(105, ny.tag(-2));
      },
      "core.os.file_write": (path, content) => {
        const logical = assetPath(ny.text(memoryRef, path, 0));
        const bytes = enc.encode(ny.text(memoryRef, content, 0));
        return persistBytes(logical, bytes) ? result(104, ny.tag(bytes.length)) : result(105, ny.tag(-5));
      },
      "core.os.file_exists": (path) => {
        const logical = assetPath(ny.text(memoryRef, path, 0));
        const exists = virtualBytes(logical) !== null || virtualDirectory(logical).length > 0;
        canvas.dataset.vfsExists = exists ? "1" : "0";
        return ny.bool(exists);
      },
      "ny_fn_core.os.file_exists": (path) => {
        const logical = assetPath(ny.text(memoryRef, path, 0));
        const exists = virtualBytes(logical) !== null || virtualDirectory(logical).length > 0;
        return ny.bool(exists);
      },
      "core.os.file_remove": (path) => {
        const logical = assetPath(ny.text(memoryRef, path, 0));
        const removed = storedBytes(logical) !== null && removePersisted(logical);
        canvas.dataset.vfsRemoved = removed ? "1" : "0";
        return removed ? result(104, ny.tag(0)) : result(105, ny.tag(-2));
      },
      "core.os.file_rename": (oldPath, newPath) => {
        const oldName = assetPath(ny.text(memoryRef, oldPath, 0));
        const newName = assetPath(ny.text(memoryRef, newPath, 0));
        const bytes = storedBytes(oldName);
        if (!bytes || !persistBytes(newName, bytes)) return result(105, ny.tag(-2));
        removePersisted(oldName);
        return result(104, ny.tag(0));
      },
      "core.os.pid": () => ny.tag(1),
      "core.os.fs.is_dir": (path) => {
        const value = virtualPath(path);
        const exists = virtualDirectoryExists(value);
        return ny.bool(exists);
      },
      "core.os.fs.list_dir": (path) => {
        const names = virtualDirectory(virtualPath(path));
        const out = ny.list(memoryRef, names.length);
        for (let i = 0; i < names.length; i++)
          ny.listSet(memoryRef, out, ny.tag(i), ny.string(memoryRef, names[i]));
        ny.listSetLen(memoryRef, out, names.length);
        return out;
      },
      "core.os.fs.make_dir": (path) => {
        const logical = virtualPath(path).replace(/^\/+|\/+$/g, "");
        if (!logical || virtualDirectoryExists(logical)) {
          return result(105, ny.tag(-17));
        }
        const slash = logical.lastIndexOf("/");
        const parent = slash > 0 ? logical.slice(0, slash) : ".";
        const made = virtualDirectoryExists(parent) && persistDir(logical);
        return made ? result(104, ny.tag(0)) : result(105, ny.tag(-2));
      },
      "core.os.fs.remove_dir": (path) => {
        const logical = virtualPath(path).replace(/^\/+|\/+$/g, "");
        if (!logical || !storedDir(logical)) {
          return result(105, ny.tag(-2));
        }
        if (virtualDirectory(logical).length) {
          return result(105, ny.tag(-39));
        }
        const removed = removePersistedDir(logical);
        return removed ? result(104, ny.tag(0)) : result(105, ny.tag(-5));
      },
      rt_str_concat: (a, b) => ny.string(memoryRef, ny.valueToString(memoryRef, a) + ny.valueToString(memoryRef, b)),
      rt_to_str: (v) => ny.string(memoryRef, ny.valueToString(memoryRef, v)),
      rt_add: (a, b) => {
        const f = ny.isFloat(memoryRef, a) || ny.isFloat(memoryRef, b);
        return ny.numericResult(memoryRef, ny.numeric(memoryRef, a) + ny.numeric(memoryRef, b), f);
      },
      rt_sub: (a, b) => {
        const f = ny.isFloat(memoryRef, a) || ny.isFloat(memoryRef, b);
        return ny.numericResult(memoryRef, ny.numeric(memoryRef, a) - ny.numeric(memoryRef, b), f);
      },
      rt_mul: (a, b) => {
        const f = ny.isFloat(memoryRef, a) || ny.isFloat(memoryRef, b);
        return ny.numericResult(memoryRef, ny.numeric(memoryRef, a) * ny.numeric(memoryRef, b), f);
      },
      rt_lt: (a, b) => ny.bool(ny.numeric(memoryRef, a) < ny.numeric(memoryRef, b)),
      rt_eq: (a, b) => {
        return ny.bool(ny.equal(memoryRef, a, b));
      },
      rt_has_tag: (v, tag) => {
        const want = BigInt.asIntN(64, BigInt(tag || 0));
        if (want === 110n) return ny.bool(ny.isFloat(memoryRef, v));
        if (want === 121n && ny.tagof(memoryRef, v) === 120n) return NY_TRUE;
        return ny.bool(ny.tagof(memoryRef, v) === want);
      },
      rt_native_has_tag: (v, tag) => {
        if (typeof v === "bigint") {
          if (v <= 4n || (v & 1n) === 1n) return NY_FALSE;
          const p = v < 0x100000000n ? Number(v) : Number(BigInt.asIntN(64, v));
          if (p <= 4) return NY_FALSE;
          const dv = ny.dv(memoryRef);
          if (p > dv.byteLength) return NY_FALSE;
          let want = tag < 0x100000000n && tag >= 0n ? Number(tag) : Number(BigInt.asIntN(64, tag));
          if ((want < 100 || want > 150) && (want & 1) === 1) want >>= 1;
          const tt = ny.tbufTag(memoryRef, p);
          if (tt) return Number(tt) === want ? NY_TRUE : NY_FALSE;
          if (!ny.isManagedObject(memoryRef, p)) return NY_FALSE;
          const hi = dv.getInt32(p - 4, true);
          if (hi === 0) {
            const mt = dv.getInt32(p - 8, true);
            if (want === 121 && mt === 120) return NY_TRUE;
            return mt === want ? NY_TRUE : NY_FALSE;
          }
          const mt64 = dv.getBigInt64(p - 8, true);
          return mt64 === BigInt(want) ? NY_TRUE : NY_FALSE;
        }
        let want = BigInt.asIntN(64, BigInt(tag || 0));
        if ((want < 100n || want > 150n) && (want & 1n) === 1n) want >>= 1n;
        const val = BigInt.asIntN(64, BigInt(v || 0));
        if (val <= 4n || (val & 1n) === 1n) return NY_FALSE;
        const got = ny.tagof(memoryRef, val);
        if (want === 121n && got === 120n) return NY_TRUE;
        return got === want ? NY_TRUE : NY_FALSE;
      },
      rt_is_bool_obj: (v) => ny.bool(BigInt.asIntN(64, BigInt(v || 0)) === NY_TRUE || BigInt.asIntN(64, BigInt(v || 0)) === NY_FALSE),
      rt_is_float_obj: (v) => ny.bool(ny.isFloat(memoryRef, v)),
      rt_is_str_obj: (v) => {
        const tag = ny.tagof(memoryRef, v);
        return ny.bool(tag === 120n || tag === 121n || looksLikeCString(v));
      },
      rt_is_ny_obj: (v) => {
        const tag = ny.tagof(memoryRef, v);
        return ny.bool(tag !== 0n && tag !== 110n);
      },
      rt_bigint_from_str: (v) => {
        const text = runtimeText(v).trim();
        try { return bigintEncode(BigInt(text)); } catch (_) { return bigintEncode(0n); }
      },
      rt_bigint_to_int: (v) => {
        const raw = bigintDecode(v);
        if (raw >= -0x4000000000000000n && raw <= 0x3fffffffffffffffn)
          return BigInt.asIntN(64, (raw << 1n) | 1n);
        return bigintEncode(raw);
      },
      rt_bigint_from_i64_raw: (v) => bigintEncode(BigInt.asIntN(64, BigInt(v || 0))),
      rt_bigint_from_int: (v) => {
        const x = BigInt.asIntN(64, BigInt(v || 0));
        return bigintEncode((x & 1n) === 1n ? x >> 1n : x);
      },
      rt_bigint_to_i64_raw: (v) => BigInt.asIntN(64, bigintDecode(v)),
      rt_bigint_cmp_raw: (a, b) => {
        const x = bigintDecode(a);
        const y = bigintDecode(b);
        return x < y ? -1n : x > y ? 1n : 0n;
      },
      rt_is_bigint_raw: (v) => ny.bool(ny.tagof(memoryRef, v) === 130n),
      rt_bigint_to_str: (v) => ny.string(memoryRef, bigintDecode(v).toString()),
      rt_bigint_add: (a, b) => bigintEncode(bigintDecode(a) + bigintDecode(b)),
      rt_bigint_sub: (a, b) => bigintEncode(bigintDecode(a) - bigintDecode(b)),
      rt_bigint_mul: (a, b) => bigintEncode(bigintDecode(a) * bigintDecode(b)),
      rt_bigint_div: (a, b) => {
        const x = bigintDecode(a);
        const y = bigintDecode(b);
        return bigintEncode(y === 0n ? 0n : x / y);
      },
      rt_fix_fn_ptr: (v) => v,
      // Browser apps do not unwind their top-level frame loop. Native defer
      // callbacks only run during that unwind, so this host keeps the stack
      // entry inert until browser lifecycle cleanup is implemented.
      rt_push_defer: () => 0n,
      rt_push_defer_owned: () => 0n,
      rt_pop_run_defer: () => 0n,
      rt_set_panic_env: () => 0n,
      rt_clear_panic_env: () => 0n,
      rt_get_panic_val: () => 0n,
      rt_trace_loc: () => 0n,
      rt_flt_box_val: (bits) => ny.fltBox(memoryRef, bits),
      rt_f64_bits: (value) => {
        SCRATCH.setFloat64(0, Number(value), true);
        return SCRATCH.getBigInt64(0, true);
      },
      rt_flt_box_val32: (bits32) => {
        SCRATCH.setUint32(0, Number(ny.int(bits32)) >>> 0, true);
        return ny.fltFromNumber(memoryRef, SCRATCH.getFloat32(0, true));
      },
      rt_flt_unbox_val: (v) => ny.fltBits(memoryRef, v),
      rt_flt_floor: (v) => ny.tag(Math.floor(ny.flt(memoryRef, v))),
      rt_flt_ceil: (v) => ny.tag(Math.ceil(ny.flt(memoryRef, v))),
      rt_flt_round: (v) => {
        const n = ny.flt(memoryRef, v);
        return ny.tag(Math.sign(n) * Math.round(Math.abs(n)));
      },
      rt_flt_is_nan: (v) => ny.bool(Number.isNaN(ny.flt(memoryRef, v))),
      rt_flt_is_inf: (v) => ny.bool(!Number.isFinite(ny.flt(memoryRef, v))),
      rt_sin_f64: Math.sin,
      rt_cos_f64: Math.cos,
      rt_tan_f64: Math.tan,
      rt_asin_f64: Math.asin,
      rt_acos_f64: Math.acos,
      rt_atan_f64: Math.atan,
      rt_atan2_f64: Math.atan2,
      rt_sinh_f64: Math.sinh,
      rt_cosh_f64: Math.cosh,
      rt_tanh_f64: Math.tanh,
      rt_exp_f64: Math.exp,
      rt_log_f64: Math.log,
      rt_log2_f64: Math.log2,
      rt_log10_f64: Math.log10,
      rt_sqrt_f64: Math.sqrt,
      rt_f64_pow: Math.pow,
      rt_fmod_f64: (a, b) => Number(a) % Number(b),
      rt_f64_floor: Math.floor,
      rt_f64_ceil: Math.ceil,
      rt_f64_round: Math.round,
      rt_floor_f64: Math.floor,
      rt_ceil_f64: Math.ceil,
      rt_round_f64: Math.round,
      rt_flt_unbox_val32: (v) => {
        SCRATCH.setFloat32(0, ny.flt(memoryRef, v), true);
        return ny.tag(SCRATCH.getUint32(0, true));
      },
      rt_flt_from_int: (v) => ny.fltFromNumber(memoryRef, ny.int(v)),
      rt_flt_to_int: (v) => ny.tag(Math.trunc(ny.flt(memoryRef, v))),
      rt_flt_trunc: (v) => ny.tag(Math.trunc(ny.flt(memoryRef, v))),
      "core.pow": (a, b) => ny.fltFromNumber(memoryRef, Math.pow(ny.numeric(memoryRef, a), ny.numeric(memoryRef, b))),
      rt_print_int: (v) => { appendStdout(String(ny.int(v))); return v; },
      rt_print_str_raw: (v) => { appendStdout(ny.valueToString(memoryRef, v)); return v; },
      rt_print_cstr: (value) => { appendStdout(runtimeCString(value)); return value; },
      rt_print_i64_raw: (value) => { appendStdout(String(BigInt.asIntN(64, BigInt(value || 0)))); return value; },
      rt_print_f64_raw: (value) => { appendStdout(String(Number(value))); return 0n; },
      rt_print_flush_raw: () => { flushStdout(); return 0n; },
      rt_print_newline: () => { flushStdout(); return 1n; },
      // exit() ends the program: unwind out of wasm and stop the frame loop.
      rt_exit: (code = 0n) => { flushStdout(); throw nyExit(ny.int(code)); },
      rt_panic: (message = 0n) => { resetBrowserBoundary(); throw new Error("Ny wasm panic: " + (message ? ny.text(memoryRef, message, 0) : "")); },
      rt_assert_cstr: (condition, message = 0n) => {
        const truth = BigInt.asIntN(64, BigInt(condition || 0));
        if (truth === 0n || truth === NY_FALSE) {
          let detail = "assert failed";
          if (message) {
            try { detail = runtimeText(message); } catch (_) {}
          }
          throw new Error("Ny wasm panic: " + detail);
        }
        return 0n;
      },
      "core.panic": (message = 0n) => { resetBrowserBoundary(); throw new Error("Ny wasm panic: " + ny.text(memoryRef, message, 0)); },
      rt_os_name: () => ny.string(memoryRef, "web"),
      rt_arch_name: () => ny.string(memoryRef, "wasm32"),
      __os_name: () => ny.string(memoryRef, "web"),
      __arch_name: () => ny.string(memoryRef, "wasm32"),
      "core.os.exit": (code = 0n) => { flushStdout(); throw nyExit(ny.int(code)); },
      "core.os.time.ticks": () => ny.tag(Math.trunc(performance.now() * 1000000)),
      __time_seconds: () => ny.tag(Math.floor(Date.now() / 1000)),
      __time_milliseconds: () => ny.tag(Date.now()),
      __ticks_ns: () => ny.tag(Math.floor(performance.now() * 1000000)),
      "core.os.time.now": () => ny.tag(Math.floor(Date.now() / 1000)),
      "core.os.time.unix": () => ny.tag(Math.floor(Date.now() / 1000)),
      "core.os.time.now_ms": () => ny.tag(Date.now()),
      "core.os.time.monotonic_ns": () => ny.tag(Math.floor(performance.now() * 1000000)),
      "core.os.time.msleep": (ms = 0n) => {
        if (!asyncifyRef.controller)
          throw new Error("core.os.time.msleep requires Asyncify instrumentation");
        asyncifyRef.controller.sleep(ny.int(ms));
        return 0n;
      },
      "core.os.fetch": webFetch,
      __web_fetch: webFetch,
      rt_web_fetch: webFetch,
      "core.os.clipboard.write": webClipboardWrite,
      "core.os.clipboard.read": webClipboardRead,
      "core.os.set_clipboard_text": webClipboardWrite,
      "core.os.get_clipboard_text": webClipboardRead,
      __web_clipboard_write: webClipboardWrite,
      __web_clipboard_read: webClipboardRead,
      rt_web_clipboard_write: webClipboardWrite,
      rt_web_clipboard_read: webClipboardRead,
      "core.os.websocket.open": websocketOpen,
      "core.os.websocket.state": websocketState,
      "core.os.websocket.send": websocketSend,
      "core.os.websocket.receive": websocketReceive,
      "core.os.websocket.close": websocketClose,
      __websocket_open: websocketOpen,
      __websocket_state: websocketState,
      __websocket_send: websocketSend,
      __websocket_receive: websocketReceive,
      __websocket_close: websocketClose,
      rt_websocket_open: websocketOpen,
      rt_websocket_state: websocketState,
      rt_websocket_send: websocketSend,
      rt_websocket_receive: websocketReceive,
      rt_websocket_close: websocketClose,
      "core.os.args.first_positive_int": (fallback = 0n) => {
        for (const arg of refreshRunArgv(meta).slice(3)) {
          const n = parseInt(arg, 10);
          if (Number.isFinite(n) && n > 0) return ny.tag(n);
        }
        return fallback;
      },
      "core.os.prim.env": () => ny.string(memoryRef, ""),
      "core.os.prim.os": () => ny.string(memoryRef, "web"),
      "core.os.os": () => ny.string(memoryRef, "web"),
      "core.os.sound.init": () => {
        const context = ensureAudio();
        return context ? NY_TRUE : NY_FALSE;
      },
      rt_sound_init: (forceAsync = 0n) => {
        void forceAsync;
        return ensureAudio() ? NY_TRUE : NY_FALSE;
      },
      rt_sound_shutdown: () => { shutdownAudio(); return 0n; },
      rt_sound_web_play: (path) => {
        const key = ny.text(memoryRef, path, 0);
        const normalized = String(key || "").replaceAll("\\", "/").replace(/^\.\//, "");
        const bytes = assetCache.get(normalized) ||
          assetCache.get(normalized.split("/").pop());
        const context = bytes ? ensureAudio() : null;
        if (!bytes || !context) {
          canvas.setAttribute("data-audio-decode", "0");
          return NY_FALSE;
        }
        const audioBytes = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
        const startSource = (buffer) => {
          canvas.setAttribute("data-audio-decode", "1");
          canvas.setAttribute("data-audio-decode-length", String(buffer.length));
          canvas.setAttribute("data-audio-decode-duration", String(Math.round(buffer.duration * 1000)));
          const source = context.createBufferSource();
          source.buffer = buffer;
          source.connect(context.destination);
          source.start(0);
          canvas.setAttribute("data-audio-source-started", "1");
          if (context.state === "suspended") context.resume().catch(() => {});
        };
        const wav = decodeWavPcm(context, audioBytes);
        if (wav) startSource(wav);
        else context.decodeAudioData(audioBytes.slice().buffer).then(startSource)
          .catch(() => canvas.setAttribute("data-audio-decode", "0"));
        return NY_TRUE;
      },
      "core.os.sound.shutdown": () => {
        shutdownAudio();
        return 0n;
      },
      "core.os.sound.get_backend_name": () => ny.string(memoryRef, ensureAudio() ? "web-audio" : "none"),
      "core.os.sound.web_play": (path) => {
        const key = ny.text(memoryRef, path, 0);
        // Ny programs commonly refer to a packed asset by its basename while
        // the web manifest retains the repository-relative path.  Match the
        // same path/basename rules used by filesystem asset reads.
        const normalized = String(key || "").replaceAll("\\", "/").replace(/^\.\//, "");
        const bytes = assetCache.get(normalized) ||
          assetCache.get(normalized.split("/").pop());
        const context = bytes ? ensureAudio() : null;
        if (!bytes || !context) {
          canvas.setAttribute("data-audio-decode", "0");
          return NY_FALSE;
        }
        const startSource = (buffer) => {
          canvas.setAttribute("data-audio-decode", "1");
          canvas.setAttribute("data-audio-decode-length", String(buffer.length));
          canvas.setAttribute("data-audio-decode-duration", String(Math.round(buffer.duration * 1000)));
          const source = context.createBufferSource();
          source.buffer = buffer;
          source.connect(context.destination);
          source.start(0);
          canvas.setAttribute("data-audio-source-started", "1");
          if (context.state === "suspended") context.resume().catch(() => {});
        };
        const wav = decodeWavPcm(context, bytes);
        if (wav) {
          startSource(wav);
          return NY_TRUE;
        }
        context.decodeAudioData(bytes.slice().buffer)
          .then(startSource)
          .catch(() => canvas.setAttribute("data-audio-decode", "0"));
        return NY_TRUE;
      },
      "core.dict.dict": () => 0n,
      "core.os.args.args": () => {
        const argv = refreshRunArgv(meta);
        const lst = ny.list(memoryRef, argv.length);
        ny.listSetLen(memoryRef, lst, argv.length);
        argv.forEach((arg, i) => ny.listSet(memoryRef, lst, ny.tag(i), ny.string(memoryRef, arg)));
        return lst;
      },
      "core.any.len": (v) => ny.tag(ny.listLen(memoryRef, v) || ny.text(memoryRef, v, 0).length),
      "core.get": (lst, idx, fallback = 0n) => ny.listGet(memoryRef, lst, idx, fallback),
      "core.any.get": (lst, idx, fallback = 0n) => ny.listGet(memoryRef, lst, idx, fallback),
      "core.index_read": (lst, idx) => ny.listGet(memoryRef, lst, idx, 0n),
      "core.range.len": (r) => {
        const start = ny.int(ny.listGet(memoryRef, r, ny.tag(0), ny.tag(0)));
        const stop = ny.int(ny.listGet(memoryRef, r, ny.tag(1), ny.tag(0)));
        const step = Math.max(1, ny.int(ny.listGet(memoryRef, r, ny.tag(2), ny.tag(1))));
        return ny.tag(Math.max(0, Math.ceil((stop - start) / step)));
      },
      "core.malloc": (size) => BigInt(ny.alloc(memoryRef, ny.int(size))),
      "core.free": () => 0n,
      "core.assert": (cond, msg = 0n) => {
        if (BigInt(cond || 0) === NY_FALSE || BigInt(cond || 0) === 0n) throw new Error("assert failed: " + ny.text(memoryRef, msg, 0));
        return cond;
      },
      "core.assert_eq": (a, b, msg = 0n) => {
        if (BigInt(a || 0) !== BigInt(b || 0) && ny.numeric(memoryRef, a) !== ny.numeric(memoryRef, b)) {
          throw new Error("assert_eq failed: " + ny.text(memoryRef, msg, 0));
        }
        return a;
      },
      "core.eq": (a, b) => ny.bool(ny.equal(memoryRef, a, b)),
      "core.contains": (container, item) => {
        const containerTag = ny.tagof(memoryRef, container);
        const itemTag = ny.tagof(memoryRef, item);
        if ((containerTag === 120n || containerTag === 121n) &&
            (itemTag === 120n || itemTag === 121n)) {
          return ny.bool(ny.text(memoryRef, container, 0).includes(ny.text(memoryRef, item, 0)));
        }
        return NY_FALSE;
      },
      "core.lt": (a, b) => ny.bool(ny.numeric(memoryRef, a) < ny.numeric(memoryRef, b)),
      "core.le": (a, b) => ny.bool(ny.numeric(memoryRef, a) <= ny.numeric(memoryRef, b)),
      "core.ge": (a, b) => ny.bool(ny.numeric(memoryRef, a) >= ny.numeric(memoryRef, b)),
      "core.gt": (a, b) => ny.bool(ny.numeric(memoryRef, a) > ny.numeric(memoryRef, b)),
      "core.math.max": (a, b) => ny.numericResult(memoryRef, Math.max(ny.numeric(memoryRef, a), ny.numeric(memoryRef, b)), ny.isFloat(memoryRef, a) || ny.isFloat(memoryRef, b)),
      "core.math.min": (a, b) => ny.numericResult(memoryRef, Math.min(ny.numeric(memoryRef, a), ny.numeric(memoryRef, b)), ny.isFloat(memoryRef, a) || ny.isFloat(memoryRef, b)),
      "core.math.abs": (a) => ny.numericResult(memoryRef, Math.abs(ny.numeric(memoryRef, a)), ny.isFloat(memoryRef, a)),
      "core.math.clamp": (v, lo, hi) => ny.numericResult(memoryRef, Math.min(Math.max(ny.numeric(memoryRef, v), ny.numeric(memoryRef, lo)), ny.numeric(memoryRef, hi)), ny.isFloat(memoryRef, v) || ny.isFloat(memoryRef, lo) || ny.isFloat(memoryRef, hi)),
      "core.math.lerp": (a, b, t) => ny.numericResult(memoryRef, ny.numeric(memoryRef, a) + (ny.numeric(memoryRef, b) - ny.numeric(memoryRef, a)) * ny.numeric(memoryRef, t), ny.isFloat(memoryRef, a) || ny.isFloat(memoryRef, b) || ny.isFloat(memoryRef, t)),
      "core.is_str": (v) => {
        const tag = ny.tagof(memoryRef, v);
        return ny.bool(tag === 120n || tag === 121n);
      },
      "core.atoi": (v) => ny.tag(parseInt(ny.text(memoryRef, v, 0), 10) || 0),
      "core.to_str": (v) => ny.string(memoryRef, ny.valueToString(memoryRef, v)),
      "core.reflect.to_str": (v) => ny.string(memoryRef, ny.valueToString(memoryRef, v)),
      "core.reflect.div": (a, b) => ny.tag(Math.trunc(ny.numeric(memoryRef, a) / Math.max(1, ny.numeric(memoryRef, b)))),
      "core.reflect.eq": (a, b) => ny.bool(ny.equal(memoryRef, a, b)),
      "core.type": (v) => ny.tag(Number(ny.tagof(memoryRef, v))),
      "core.ok": (v) => v,
      "core.term.write_str": () => 0n,
      "core.term.color": (s) => s || 0n,
      "core.term.tui_begin": () => 0n,
      "core.term.tui_end": () => 0n,
      "core.term.poll_key": () => ny.tag(0),
      "core.term.is_quit_key": () => ny.tag(0),
      "core.term.canvas": () => 0n,
      "core.term.canvas_clear": () => 0n,
      "core.term.canvas_set": () => 0n,
      "core.term.canvas_refresh": () => 0n,
      "core.term.get_terminal_size": () => 0n,
      __multi3: (out, aLo, aHi, bLo, bHi) => {
        const mask = (1n << 64n) - 1n;
        const a = (BigInt.asIntN(64, BigInt(aHi || 0)) << 64n) | (BigInt(aLo || 0) & mask);
        const b = (BigInt.asIntN(64, BigInt(bHi || 0)) << 64n) | (BigInt(bLo || 0) & mask);
        const product = BigInt.asIntN(128, a * b);
        ny.writeI64(memoryRef, Number(out), BigInt.asIntN(64, product & mask));
        ny.writeI64(memoryRef, Number(out) + 8, BigInt.asIntN(64, product >> 64n));
        return 0n;
      },
    };
  }

  // Wasm function signatures by table slot, read from the module bytes:
  // Ny function values are table indices here (ptrtoint of the function).
  function wasmTableSignatures(bytes) {
    const d = new Uint8Array(bytes);
    let i = 8, end = d.length;
    const byte = () => {
      if (i >= end) throw new RangeError("Truncated Wasm table metadata");
      return d[i++];
    };
    const leb = () => {
      let result = 0;
      for (let shift = 0; shift < 35; shift += 7) {
        const value = byte();
        result |= (value & 127) << shift;
        if (!(value & 128)) return result >>> 0;
      }
      throw new RangeError("Invalid Wasm table index");
    };
    // Read the size before advancing: leb() moves the same cursor.
    const skipName = () => { const length = leb(); i += length; };
    const limits = () => { const flags = leb(); leb(); if (flags & 1) leb(); };
    const types = [], funcTypes = [], slots = new Map();
    while (i < d.length) {
      end = d.length;
      const id = byte(), size = leb();
      end = i + size;
      if (end > d.length) throw new RangeError("Truncated Wasm section");
      if (id === 1) {
        for (let n = leb(); n > 0; n--) {
          if (byte() !== 0x60) throw new Error("Unsupported Wasm callback type");
          const params = [];
          for (let k = leb(); k > 0; k--) params.push(byte());
          const results = [];
          for (let k = leb(); k > 0; k--) results.push(byte());
          types.push({ params, result: results[0] || 0 });
        }
      } else if (id === 2) {
        for (let n = leb(); n > 0; n--) {
          skipName();
          skipName();
          switch (byte()) {
            case 0: funcTypes.push(types[leb()]); break;
            case 1: byte(); limits(); break;
            case 2: limits(); break;
            case 3: byte(); byte(); break;
            case 4: byte(); leb(); break;
            default: throw new Error("Unsupported Wasm import kind");
          }
        }
      } else if (id === 3) {
        for (let n = leb(); n > 0; n--) funcTypes.push(types[leb()]);
      } else if (id === 9) {
        for (let n = leb(); n > 0; n--) {
          const flags = leb();
          const active = !(flags & 1);
          const table = active && (flags & 2) ? leb() : 0;
          let offset = 0;
          if (active) {
            if (byte() !== 0x41) throw new Error("Expected constant callback table offset");
            offset = leb();
            if (byte() !== 0x0b) throw new Error("Unsupported callback table offset");
          }
          if (flags & 3) byte(); // elemkind or reference type
          for (let k = leb(), at = offset; k > 0; k--, at++) {
            let index;
            if (flags & 4) {
              const op = byte();
              if (op === 0xd2) index = leb(); // ref.func
              else if (op === 0xd0) leb(); // ref.null
              else throw new Error("Unsupported Wasm table initializer");
              if (byte() !== 0x0b) throw new Error("Invalid Wasm table initializer");
            } else index = leb();
            if (active && table === 0) {
              if (index === undefined) slots.delete(at);
              else slots.set(at, funcTypes[index]);
            }
          }
        }
      }
      i = end;
    }
    return slots;
  }

  // Runtime helpers the native runtime has and older browser hosts lacked.
  // Single-threaded stand-ins keep atomics and threads correct in one tab.
  function addRuntimeFallbacks(host, memoryRef) {
    const view = () => ny.dv(memoryRef);
    const F64 = 0x7c, F32 = 0x7d, I32 = 0x7f;
    const num = v => ny.isFloat(memoryRef, v) ? ny.flt(memoryRef, v) : ny.int(v);
    const boxF = x => ny.fltFromNumber(memoryRef, x);
    const callable = (fn) => {
      const table = memoryRef.instance?.exports?.__indirect_function_table;
      // ny --wasm encodes a function value as 2*slot + 0x60000000 (main.c).
      let idx = Number(BigInt.asIntN(64, BigInt(fn || 0)));
      if (idx >= 0x60000000 && !(idx & 1)) idx = (idx - 0x60000000) / 2;
      if (!table || idx <= 0 || idx >= table.length) throw new Error("call of a non-function value " + String(fn));
      const f = table.get(idx);
      if (!f) throw new Error("call of an empty table slot " + idx);
      memoryRef.signatures ||= wasmTableSignatures(memoryRef.bytes);
      return { f, sig: memoryRef.signatures.get(idx) || { params: new Array(f.length).fill(0x7e), result: 0x7e } };
    };
    // ABI marks ride in the value's high bits as in the native runtime
    // (shared.h): bool 62, tagged args 61, raw result 60, word args 59,
    // f64 result 58. Typed callees take raw integers; legacy dynamic
    // formals take (value, length, tag) triplets.
    const MARKS = 0x7cn << 56n;
    // A closure is a 16-byte object tagged 107 at p-8: [code, env]. Its
    // code takes env first, then each argument as (value, length, tag).
    const closureOf = (value) => {
      const p = Number(BigInt.asIntN(64, value));
      const mem = (memoryRef.memory || fallbackMemory).buffer.byteLength;
      if (p < 4096 || p + 16 > mem || (p & 7)) return null;
      const dv = view();
      if (dv.getBigInt64(p - 8, true) !== 107n) return null;
      return { code: dv.getBigInt64(p, true), env: dv.getBigInt64(p + 8, true) };
    };
    const triplet = v => [v, ny.tagof(memoryRef, v) === 120n || ny.tagof(memoryRef, v) === 121n ? host.rt_len(v) : 0n,
                          host.rt_value_tag ? host.rt_value_tag(v) : 0n];
    const invoke = (fn, args, anyAbi) => {
      const word = BigInt.asUintN(64, BigInt(fn || 0));
      const marks = word & MARKS;
      const closure = closureOf(word & ~MARKS);
      const { f, sig } = callable(closure ? closure.code : word & ~MARKS);
      const tagged = (marks >> 61n) & 1n, rawResult = (marks >> 60n) & 1n, words = (marks >> 59n) & 1n;
      const boolResult = (marks >> 62n) & 1n;
      const untag = anyAbi && words && !tagged && !closure;
      let list = args;
      const formals = sig.params.length - (closure ? 1 : 0);
      if (formals === 3 * args.length && args.length && sig.params.every(t => t === 0x7e))
        list = args.flatMap(triplet);
      if (closure) list = [closure.env, ...list];
      const conv = sig.params.map((t, k) => {
        const v = k < list.length ? BigInt(list[k]) : 1n;
        if (t === F64 || t === F32) return num(v);
        const raw = untag && (v & 1n) ? BigInt.asIntN(64, v) >> 1n : v;
        if (t === I32) return Number(BigInt.asIntN(32, raw));
        return raw;
      });
      const r = f(...conv);
      if (sig.result === F64 || sig.result === F32) return boxF(r);
      if (!sig.result) return 0n;
      const out = sig.result === I32 ? BigInt(r) : r;
      if (boolResult && (out === 0n || out === 1n)) return out ? 8n : 2n;
      if (rawResult || untag) return (BigInt.asIntN(64, out) << 1n) | 1n;
      return out;
    };
    const fb = {};
    for (let n = 0; n <= 15; n++) {
      fb["rt_call" + n] = (fn, ...a) => invoke(fn, a, false);
      fb["rt_call_any" + n] = (fn, ...a) => invoke(fn, a, true);
    }
    for (const name of ["rt_call0_i32", "rt_call0_ptr", "rt_call1_i64", "rt_call1_ptr", "rt_call2_ptr", "rt_call2_ptr_u32",
                        "rt_call3_ptr", "rt_call3_ptr_u64_ptr_i32", "rt_call4_ptr_ptr_ptr_ptr_i32", "rt_call4_ptr_u32_u64_ptr_i32",
                        "rt_call4_ptr_u64_ptr_ptr_i32"])
      fb[name] = (fn, ...a) => invoke(fn, a, false);
    for (const name of ["rt_call0_void", "rt_call1_void", "rt_call2_void", "rt_call3_void", "rt_call4_void", "rt_call9_void",
                        "rt_call1_f32_void", "rt_call1_u32_void", "rt_call4_f32_void"])
      fb[name] = (fn, ...a) => { invoke(fn, a, false); return 0n; };
    const markers = {
      rt_mark_dynamic_bool_callable: 1n << 62n,
      rt_mark_dynamic_bool_callable_tagged_args: (1n << 62n) | (1n << 61n),
      rt_mark_dynamic_bool_callable_word_args: (1n << 62n) | (1n << 59n),
      rt_mark_dynamic_callable_tagged_args: 1n << 61n,
      rt_mark_dynamic_callable_word_args: 1n << 59n,
      rt_mark_dynamic_callable_tagged_word_args: (1n << 61n) | (1n << 59n),
      rt_mark_dynamic_callable_word_args_raw_result: (1n << 59n) | (1n << 60n),
      rt_mark_dynamic_callable_tagged_word_args_raw_result: (1n << 61n) | (1n << 59n) | (1n << 60n),
      rt_mark_dynamic_callable_word_args_f64_result: (1n << 59n) | (1n << 58n),
      rt_mark_dynamic_callable_tagged_word_args_f64_result: (1n << 61n) | (1n << 59n) | (1n << 58n),
      rt_mark_dynamic_callable: 0n,
    };
    for (const [name, bits] of Object.entries(markers))
      fb[name] = fn => fn ? BigInt.asIntN(64, BigInt.asUintN(64, BigInt(fn)) | bits) : fn;
    const unary = { acos: Math.acos, asin: Math.asin, atan: Math.atan, tan: Math.tan, log10: Math.log10, log2: Math.log2 };
    for (const [k, f] of Object.entries(unary)) fb["rt_flt_" + k] = v => boxF(f(num(v)));
    fb.rt_flt_atan2 = (y, x) => boxF(Math.atan2(num(y), num(x)));
    fb.rt_flt_fmod = (a, b) => boxF(num(a) % num(b));
    fb.rt_exp_f64 = v => Math.exp(v);
    fb.rt_log_f64 = v => Math.log(v);
    fb.rt_flt_hash = v => { SCRATCH.setFloat64(0, num(v)); return BigInt.asIntN(64, SCRATCH.getBigInt64(0) * 0x9E3779B97F4A7C15n); };
    fb.rt_f64_from_bits = bits => { SCRATCH.setBigInt64(0, BigInt.asIntN(64, BigInt(bits || 0)), true); return SCRATCH.getFloat64(0, true); };
    fb.rt_bigint_pow = (base, exp) => {
      let b = BigInt(ny.int(base)), e = BigInt(ny.int(exp));
      if (e < 0n) return ny.tag(0);
      let r = 1n;
      while (e > 0n) { if (e & 1n) r *= b; b *= b; e >>= 1n; }
      return ny.tag(Number(r));
    };
    fb.rt_str_hash = v => { const t = ny.text(memoryRef, v, 0); let h = 0xcbf29ce484222325n; for (let k = 0; k < t.length; k++) h = BigInt.asIntN(64, (h ^ BigInt(t.charCodeAt(k))) * 0x100000001b3n); return h; };
    fb.rt_any_mod = (a, b) => {
      if (ny.isFloat(memoryRef, a) || ny.isFloat(memoryRef, b)) return boxF(num(a) % num(b));
      const x = BigInt(ny.int(a)), y = BigInt(ny.int(b));
      if (!y) return ny.tag(0);
      return ((x % y) << 1n) | 1n;  // truncated, like the native runtime
    };
    fb.rt_raw_add = (a, b) => BigInt.asIntN(64, BigInt(a) + BigInt(b));
    const slot = (addr, idx) => Number(addr) + Number(idx) * 8;
    fb.rt_atomic_load64 = (addr, idx) => view().getBigInt64(slot(addr, idx), true);
    fb.rt_atomic_store64 = (addr, idx, v) => { view().setBigInt64(slot(addr, idx), BigInt.asIntN(64, v), true); return v; };
    fb.rt_atomic_exchange64 = (addr, idx, v) => { const o = view().getBigInt64(slot(addr, idx), true); view().setBigInt64(slot(addr, idx), BigInt.asIntN(64, v), true); return o; };
    fb.rt_atomic_cas64 = (addr, idx, expected, desired) => {
      const o = view().getBigInt64(slot(addr, idx), true);
      if (o === BigInt.asIntN(64, expected)) view().setBigInt64(slot(addr, idx), BigInt.asIntN(64, desired), true);
      return o;
    };
    fb.rt_sequence_len_raw = v => host.rt_len(v);
    fb.rt_dict_len_raw = v => host.rt_len(v);
    fb.rt_malloc_raw_i64 = n => host.rt_malloc_i64(n);
    fb.rt_runtime_alloc_count_raw = () => BigInt(memoryRef.allocCount || 0);
    fb.rt_runtime_realloc_count_raw = () => BigInt(memoryRef.reallocCount || 0);
    fb.rt_tbuf_is_raw = b => ny.tbufTag(memoryRef, ny.ptr(b)) ? 1n : 0n;
    fb.ny_web_canvas_width = () => 0n;
    fb.ny_web_canvas_height = () => 0n;
    fb.ny_web_3d_draw_mesh_f32 = () => NY_FALSE;
    fb.ny_web_3d_flush_meshes = () => {};
    fb.rt_tbuf_index_any = (b, i) => host.rt_tbuf_index_any_raw(b, i);
    fb.rt_tbuf_index_f64 = (b, i) => host.rt_tbuf_index_any_f64(b, i);
    fb.rt_value_index_read_raw = (v, i, f = 0n) => host.rt_value_get_index_raw ? host.rt_value_get_index_raw(v, i, f) : f;
    fb.rt_result_unwrap_or_raw = (v, f) => { try { return host.rt_result_unwrap_raw(v); } catch (_) { return f; } };
    fb.rt_sort_any = v => host.rt_sort_list(v);
    fb.rt_sorted_any = v => host.rt_sort_list(host.rt_tbuf_clone_raw ? host.rt_tbuf_clone_raw(v) : v);
    fb.rt_cstr_cmp = (a, b) => { const x = ny.text(memoryRef, a, 0), y = ny.text(memoryRef, b, 0); return BigInt(x < y ? -1 : x > y ? 1 : 0); };
    fb.rt_cstr_slice = (sp, a, b) => { const t = ny.text(memoryRef, sp, 0); return ny.string(memoryRef, t.slice(Number(a), Number(b))); };
    fb.rt_cstr_index_read_raw = (sp, i) => { const t = ny.text(memoryRef, sp, 0); const k = ny.int(i); return ny.string(memoryRef, t.charAt(k < 0 ? t.length + k : k)); };
    fb.rt_str_repeat_raw = (v, n) => ny.string(memoryRef, ny.text(memoryRef, v, 0).repeat(Math.max(0, Number(n))));
    fb.rt_bytes_index_read_raw = (b, i) => BigInt(ny.u8(memoryRef)[ny.ptr(b) + Number(i)] || 0);
    fb.rt_f64_to_json_str = v => ny.string(memoryRef, JSON.stringify(num(v)));
    // clear() preserves storage and identity. Animated scenes rebuild
    // their dirty-node list every frame, so a no-op here grows it forever.
    fb.rt_clear_raw = v => {
      const table = ny.getTbuf(memoryRef, ny.ptr(v));
      if (!table) return host.rt_dict_clear_raw(v);
      if (!table.isTuple) {
        table.count = 0;
        table.values.length = 0;
        ny.tbufWriteCount(memoryRef, table);
      }
      return v;
    };
    // Threads run their body inline; hot reload never fires in a browser.
    fb.rt_thread_spawn_call_abi = (fn, arg) => { invoke(fn, [arg], true); return 1n; };
    fb.rt_thread_join = () => 0n;
    for (const name of ["rt_hot_changed", "rt_hot_poll", "rt_hot_status", "rt_hot_watch"]) fb[name] = () => 0n;
    fb.rt_simmd_prefetch = () => 0n;
    fb.rt_simmd_ctz64_i64 = v => { v = BigInt.asUintN(64, v); if (!v) return 64n; let n = 0n; while (!(v & 1n)) { v >>= 1n; n++; } return n; };
    fb.rt_simmd_rotl32_i64 = (v, r) => { const x = Number(BigInt.asUintN(32, v)), k = Number(r) & 31; return BigInt(((x << k) | (x >>> (32 - k))) >>> 0); };
    fb.rt_simd_mat4_mul_ptr = (out, a, b) => {
      const dv = view(), o = Number(out), pa = Number(a), pb = Number(b), r = new Float32Array(16);
      for (let c = 0; c < 4; c++) for (let row = 0; row < 4; row++) {
        let s = 0; for (let k = 0; k < 4; k++) s += dv.getFloat32(pa + (k * 4 + row) * 4, true) * dv.getFloat32(pb + (c * 4 + k) * 4, true);
        r[c * 4 + row] = s;
      }
      for (let k = 0; k < 16; k++) dv.setFloat32(o + k * 4, r[k], true);
      return out;
    };
    const u8 = () => ny.u8(memoryRef);
    const sha256 = (bytes) => {
      const K = new Uint32Array([0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2]);
      const H = new Uint32Array([0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19]);
      const n = bytes.length, total = Math.ceil((n + 9) / 64) * 64, m = new Uint8Array(total);
      m.set(bytes); m[n] = 0x80;
      const dv = new DataView(m.buffer); dv.setUint32(total - 4, (n * 8) >>> 0); dv.setUint32(total - 8, Math.floor(n / 0x20000000));
      const w = new Uint32Array(64), r = (x, k) => (x >>> k) | (x << (32 - k));
      for (let o = 0; o < total; o += 64) {
        for (let i = 0; i < 16; i++) w[i] = dv.getUint32(o + i * 4);
        for (let i = 16; i < 64; i++) w[i] = (w[i-16] + (r(w[i-15],7) ^ r(w[i-15],18) ^ (w[i-15] >>> 3)) + w[i-7] + (r(w[i-2],17) ^ r(w[i-2],19) ^ (w[i-2] >>> 10))) >>> 0;
        let [a, b, c, d, e, f, g, h] = H;
        for (let i = 0; i < 64; i++) {
          const t1 = (h + (r(e,6) ^ r(e,11) ^ r(e,25)) + ((e & f) ^ (~e & g)) + K[i] + w[i]) >>> 0;
          const t2 = ((r(a,2) ^ r(a,13) ^ r(a,22)) + ((a & b) ^ (a & c) ^ (b & c))) >>> 0;
          h = g; g = f; f = e; e = (d + t1) >>> 0; d = c; c = b; b = a; a = (t1 + t2) >>> 0;
        }
        H[0] += a; H[1] += b; H[2] += c; H[3] += d; H[4] += e; H[5] += f; H[6] += g; H[7] += h;
      }
      const out = new Uint8Array(32), ov = new DataView(out.buffer);
      for (let i = 0; i < 8; i++) ov.setUint32(i * 4, H[i]);
      return out;
    };
    fb.rt_simmd_sha256_digest_mem = (data, len) => {
      const p = ny.ptr(data), n = Number(len);
      const digest = sha256(u8().slice(p, p + n));
      const out = ny.list(memoryRef, 32);
      ny.listSetLen(memoryRef, out, 32);
      for (let i = 0; i < 32; i++) ny.listSet(memoryRef, out, ny.tag(i), ny.tag(digest[i]));
      return BigInt(out);
    };
    fb.rt_copy_strided32_raw = (dst, ds, src, ss, count, words) => {
      const m = u8(), width = Number(words) * 4;
      for (let i = 0, d = Number(dst), s2 = Number(src); i < Number(count); i++, d += Number(ds), s2 += Number(ss)) m.copyWithin(d, s2, s2 + width);
      return 1n;
    };
    fb.rt_fill_strided32_raw = (dst, ds, count, bits) => {
      const dv = view();
      for (let i = 0, d = Number(dst); i < Number(count); i++, d += Number(ds)) dv.setUint32(d, Number(BigInt.asUintN(32, bits)), true);
      return 1n;
    };
    fb.rt_copy_uint_strided_raw = (dst, dw, src, ss, sw, count) => {
      const dv = view(); dw = Number(dw); sw = Number(sw);
      const get = sw === 4 ? o => dv.getUint32(o, true) : sw === 2 ? o => dv.getUint16(o, true) : o => dv.getUint8(o);
      const set = dw === 4 ? (o, v) => dv.setUint32(o, v >>> 0, true) : dw === 2 ? (o, v) => dv.setUint16(o, v & 0xffff, true) : (o, v) => dv.setUint8(o, v & 255);
      for (let i = 0, d = Number(dst), s2 = Number(src); i < Number(count); i++, d += dw, s2 += Number(ss)) set(d, get(s2));
      return 1n;
    };
    fb.rt_normalize_strided3_f32_raw = (dst, ds, count) => {
      const dv = view();
      for (let i = 0, d = Number(dst); i < Number(count); i++, d += Number(ds)) {
        const x = dv.getFloat32(d, true), y = dv.getFloat32(d + 4, true), z = dv.getFloat32(d + 8, true);
        const len = Math.sqrt(Math.fround(Math.fround(Math.fround(x * x) + Math.fround(y * y)) + Math.fround(z * z)));
        if (len > 0.00001) { dv.setFloat32(d, x / len, true); dv.setFloat32(d + 4, y / len, true); dv.setFloat32(d + 8, z / len, true); }
      }
      return 1n;
    };
    fb.rt_bounds_strided3_f32_raw = (src, ss, count, out) => {
      const dv = view(); const lo = [1e9, 1e9, 1e9], hi = [-1e9, -1e9, -1e9];
      for (let i = 0, p = Number(src); i < Number(count); i++, p += Number(ss))
        for (let k = 0; k < 3; k++) { const v = dv.getFloat32(p + k * 4, true); if (v < lo[k]) lo[k] = v; if (v > hi[k]) hi[k] = v; }
      [...lo, ...hi].forEach((v, k) => dv.setFloat64(Number(out) + k * 8, v, true));
      return 1n;
    };
    fb.rt_axpy_strided3_f32_raw = (dst, ds, src, ss, count, wBits) => {
      const dv = view(); const tmp = new DataView(new ArrayBuffer(4)); tmp.setUint32(0, Number(BigInt.asUintN(32, wBits)), true);
      const w = tmp.getFloat32(0, true);
      for (let i = 0, d = Number(dst), s2 = Number(src); i < Number(count); i++, d += Number(ds), s2 += Number(ss))
        for (let k = 0; k < 12; k += 4) dv.setFloat32(d + k, dv.getFloat32(d + k, true) + dv.getFloat32(s2 + k, true) * w, true);
      return 1n;
    };
    fb.rt_simmd_u8x16_shuffle_ptr = (dst, src, idx) => {
      const m = u8(), s2 = m.slice(Number(src), Number(src) + 16), ix = m.slice(Number(idx), Number(idx) + 16);
      for (let i = 0; i < 16; i++) m[Number(dst) + i] = ix[i] & 0x80 ? 0 : s2[ix[i] & 15];
      return dst;
    };
    fb.fclose = () => 0n;
    // try blocks: setjmp returns 0 so the protected body runs; a panic
    // inside it surfaces as a JS error (wasm32 has no longjmp here).
    fb._setjmp = () => 0n;
    fb.rt_tbuf_set_f64_bits = (buf, i, bits) => host.rt_tbuf_set_tagged(buf, i, ny.fltBox(memoryRef, BigInt.asIntN(64, bits)));
    const tbufItems = (buf) => {
      const out = [], n = Number(host.rt_tbuf_len_raw(buf));
      for (let i = 0; i < n; i++) out.push(host.rt_tbuf_index_any_raw(buf, BigInt(i)));
      return out;
    };
    const tbufFrom = (items) => {
      let out = host.rt_list_new_raw(BigInt(items.length));
      for (const v of items) out = host.rt_tbuf_append_tagged(out, v, 0n) || out;
      return out;
    };
    fb.rt_tbuf_slice = (buf, a, b) => {
      const items = tbufItems(buf), n = items.length;
      let lo = Number(BigInt.asIntN(64, a)), hi = Number(BigInt.asIntN(64, b));
      if (lo < 0) lo += n; if (hi < 0) hi += n;
      return tbufFrom(items.slice(Math.max(0, lo), Math.min(n, hi)));
    };
    fb.rt_tbuf_concat_raw = (a, b) => tbufFrom([...tbufItems(a), ...tbufItems(b)]);
    fb.rt_any_collection_remove_raw = (value, key) => {
      if (host.rt_dict_delete_raw) return host.rt_dict_delete_raw(value, key);
      if (host.rt_dict_del) return host.rt_dict_del(value, key);
      const table = globalThis.__nyWebDicts[ny.ptr(value)];
      if (table) {
        const tag = ny.tagof(memoryRef, key);
        const k = tag === 120n || tag === 121n ? ny.text(memoryRef, key, 0) : ((BigInt.asIntN(64, BigInt(key || 0)) & 1n) === 1n ? BigInt.asIntN(64, BigInt(key || 0)) >> 1n : BigInt.asIntN(64, BigInt(key || 0)));
        table.delete(k);
      }
      return value;
    };
    for (const [k, f] of Object.entries(fb)) if (!host[k]) host[k] = f;
    return host;
  }

  function makeImports(meta, module, memoryRef) {
    const asyncifyRef = { controller: null, closed: false };
    const host = { ...makeRuntimeImports(meta, memoryRef, asyncifyRef), ...makeWebImports(meta, memoryRef), ...makeUiImports(memoryRef, asyncifyRef), ...makeSurfaceImports(memoryRef) };
    addRuntimeFallbacks(host, memoryRef);
    const imports = {};
    for (const imp of WebAssembly.Module.imports(module)) {
      if (!imports[imp.module]) imports[imp.module] = {};
      if (imp.kind === "memory") imports[imp.module][imp.name] = memoryRef.memory;
      else if (imp.kind === "table") imports[imp.module][imp.name] = new WebAssembly.Table({ initial: 0, element: "anyfunc" });
      else if (imp.kind === "global") imports[imp.module][imp.name] = new WebAssembly.Global({ value: "i64", mutable: true }, 0n);
      else if (imp.kind === "function") {
        /* Never turn an unresolved host capability into a successful zero.
         * The wasm module must either have an explicit adapter above or fail
         * at instantiation with the exact missing module and symbol. This
         * keeps unsupported runtime features observable instead of silently
         * corrupting later state. */
        if (!host[imp.name]) (window.__nyMissingImports ||= []).push(imp.name);
        const fn = host[imp.name] || (() => {
          if (/^(?:FT_|egl[A-Z]|gl[A-Z]|vk[A-Z]|wl_[a-z]|jack_[a-z]|pa_[a-z]|snd_[a-z])/.test(imp.name) ||
              ["_setjmp", "poll", "xkb_state_mod_index_is_active"].includes(imp.name)) {
            throw new Error(`${meta.id}: native renderer import ${imp.module}.${imp.name} is unreachable in the browser`);
          }
          throw new Error(`${meta.id}: unsupported import ${imp.module}.${imp.name}`);
        });
        if (_profileImports) {
          const name = imp.name;
          imports[imp.module][name] = (...args) => {
            const t0 = performance.now();
            try { return fn(...args); }
            finally {
              let e = _perf.imports[name];
              if (!e) e = _perf.imports[name] = { calls: 0, ms: 0 };
              e.calls++;
              e.ms += performance.now() - t0;
            }
          };
        } else {
          imports[imp.module][imp.name] = fn;
        }
      }
    }
    return { imports, asyncifyRef };
  }

  /*
   * Headless-Chromium self-test for the touch host imports.
   *
   * The browser test harness runs `chromium --dump-dom` with no CDP, so it
   * cannot synthesize input events itself. Instead, when the page is loaded
   * with `#touch-selftest`, this routine dispatches a real TouchEvent
   * sequence on the canvas after the app starts; the fixture reads the touch
   * state through the public input facade and echoes it back via
   * `core.os.render.window.test_report_touch` into data-touch-* attributes, which
   * the harness greps out of --dump-dom.
   */
  function scheduleTouchSelftest(canvas) {
    if (!canvas) return;
    const r = canvas.getBoundingClientRect();
    /* Map a logical stage point (e.g. stage 80,60) back to a CSS client point
       that updateTouches() will scale back to the same stage coordinates. */
    const sx = r.width / Math.max(1, stage.width);
    const sy = r.height / Math.max(1, stage.height);
    const mk = (type, id, stageX, stageY) => {
      const cx = r.left + stageX * sx;
      const cy = r.top + stageY * sy;
      const touch = window.Touch
        ? new Touch({ identifier: id, target: canvas, clientX: cx, clientY: cy })
        : { identifier: id, target: canvas, clientX: cx, clientY: cy };
      if (window.TouchEvent && window.Touch) {
        return new TouchEvent(type, { cancelable: true, bubbles: true, changedTouches: [touch], touches: [touch] });
      }
      /* Headless Chromium currently exposes TouchEvent without exposing the
         Touch constructor.  The host only consumes the iterable touch-list
         fields, so an Event with standards-shaped properties is sufficient
         and keeps this self-test independent of device emulation. */
      const event = new Event(type, { cancelable: true, bubbles: true });
      Object.defineProperty(event, "changedTouches", { value: [touch] });
      Object.defineProperty(event, "touches", { value: [touch] });
      return event;
    };
    /* The fixture stops the loop as soon as it observes active touch and
       echoes the observed count, so keep the touch held rather than racing a
       quick touchend: any frame after touchstart reliably sees count > 0. */
    setTimeout(() => {
      canvas.dispatchEvent(mk("touchstart", 7, 80, 60));
      canvas.dispatchEvent(mk("touchmove", 7, 90, 70));
      setTimeout(() => canvas.dispatchEvent(mk("touchend", 7, 90, 70)), 4600);
      canvas.dataset.touchSelftest = "1";
    }, 0);
  }

  /* Inject a synthetic standard-mapped Gamepad so the headless self-test can
     prove the mapping code: connect one pad, press button 0 ("A") and move the
     left stick, which the fixture echoes back via test_report_gamepad. */
  function scheduleGamepadSelftest() {
    window.__nyFakeGamepads = () => [null, {
      id: "NY-Fake-Gamepad",
      index: 1,
      connected: true,
      mapping: "standard",
      touch: true,
      axes: [0.5, -0.25, 0, 0],
      buttons: Array.from({ length: 16 }, (_, i) => ({ pressed: i === 0, touched: i === 0, value: i === 0 ? 1.0 : 0.0 })),
    }];
  }

  async function loadRuntime(meta) {
    const token = ++runtimeToken;
    currentRuntime = null;
    setStageMode(wantsCliStage(meta, null) ? "cli" : "web");
    refreshCliStage();
    setKernelStatus();
    if (!meta.wasm && !meta.wasmBytes && !meta.wasmBase64) {
      resetOutput([meta.title || meta.id, "artifact missing", "Build with ./make wasm or load a local file."]);
      if (wantsCliStage(meta, null)) refreshCliStage();
      else drawStatusSurface("Artifact missing", [meta.title || meta.id, "Build with ./make wasm or load a local file."]);
      return;
    }
    try {
      const _preT0 = _perf ? performance.now() : 0;
      await preloadAssets(meta);
      if (_perf) { _perf.startup.preloadMs = performance.now() - _preT0; _perf.startup.assetsCount = loadedAssetCount; }
      if (token !== runtimeToken || currentMeta !== meta) return;
      const bytes = meta.wasmBytes || (meta.wasmBase64 ? (() => {
        const raw = atob(meta.wasmBase64);
        const b = new Uint8Array(raw.length);
        for (let i = 0; i < raw.length; i++) b[i] = raw.charCodeAt(i);
        return b;
      })() : await (await fetch(meta.wasm)).arrayBuffer());

      const _wcT0 = _perf ? performance.now() : 0;
      const module = await WebAssembly.compile(bytes);
      if (_perf) { _perf.startup.wasmCompileMs = performance.now() - _wcT0; _perf.startup.wasmBytes = bytes.byteLength; }
      const memoryRef = { memory: fallbackMemory, heapTop: 1048576, heapStart: 1048576, _u8: null, _dv: null, _bufLen: 0, _objBits: null, _objFallback: null, _internedStrings: new Map(), bytes };
      const importState = makeImports(meta, module, memoryRef);
      const _wiT0 = _perf ? performance.now() : 0;
      const instance = await WebAssembly.instantiate(module, importState.imports);
      if (_perf) _perf.startup.wasmInstantiateMs = performance.now() - _wiT0;
      if (token !== runtimeToken || currentMeta !== meta) return;
      memoryRef.memory = instance.exports.memory || memoryRef.memory;
      let heapBase = 1048576;
      const hbExport = instance.exports.__heap_base;
      if (hbExport !== undefined && hbExport !== null) {
        const rawHb = Number(typeof hbExport === "object" && "value" in hbExport ? hbExport.value : hbExport);
        if (Number.isFinite(rawHb) && rawHb > 0) heapBase = (rawHb + 15) & ~15;
      } else {
        const u = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
        if (u.length > 8 && u[0] === 0 && u[1] === 0x61 && u[2] === 0x73 && u[3] === 0x6d) {
          let p = 8, maxEnd = 0;
          const uleb = () => { let v = 0, s = 0, b; do { b = u[p++]; v |= (b & 0x7f) << s; s += 7; } while (b & 0x80 && p < u.length); return v >>> 0; };
          const sleb = () => { let v = 0, s = 0, b; do { b = u[p++]; v |= (b & 0x7f) << s; s += 7; } while (b & 0x80 && p < u.length); if (s < 32 && (b & 0x40)) v |= (~0 << s); return v; };
          while (p < u.length) {
            const id = u[p++], size = uleb(), end = p + size;
            if (id === 11 && end <= u.length) {
              const count = uleb();
              for (let i = 0; i < count && p < end; i++) {
                const flags = uleb();
                if (flags === 0 && u[p] === 0x41) {
                  p++; const off = sleb();
                  if (u[p++] === 0x0b) { const len = uleb(); if (off >= 0 && off + len > maxEnd) maxEnd = off + len; p += len; } else break;
                } else if (flags === 2) {
                  uleb();
                  if (u[p] === 0x41) { p++; const off = sleb(); if (u[p++] === 0x0b) { const len = uleb(); if (off >= 0 && off + len > maxEnd) maxEnd = off + len; p += len; } else break; } else break;
                } else if (flags === 1) {
                  p += uleb();
                } else break;
              }
              break;
            }
            p = end;
          }
          if (maxEnd > 1048576) heapBase = (maxEnd + 2097152 + 65535) & ~65535;
        }
      }
      memoryRef.heapTop = Math.max(memoryRef.heapTop || 0, heapBase);
      memoryRef._heapBase = heapBase;
      memoryRef._u8 = null;
      memoryRef._dv = null;
      memoryRef._bufLen = 0;
      memoryRef.instance = instance;
      const entry = selectedEntry(instance.exports);
      const browserEntry = Boolean(meta.asyncify) || ["ny_web_frame", "ny_web_render", "ny_web_main"].some(n => typeof instance.exports[n] === "function");
      const oneShot = !browserEntry;
      currentRuntime = { id: meta.id, exports: instance.exports, memory: memoryRef.memory, memoryRef, entry, ran: false, oneShot, asyncify: null };
      if (meta.asyncify) {
        if (!entry || typeof instance.exports.asyncify_get_state !== "function") throw new Error(`${meta.id}: asyncify metadata does not match this Wasm module`);
        currentRuntime.asyncify = makeAsyncify(instance, memoryRef, () => instance.exports[entry]());
        importState.asyncifyRef.controller = currentRuntime.asyncify;
      }
      memoryRef.heapStart = Math.min(memoryRef.heapTop || 1048576, memoryRef.asyncifyStart || 1048576);
      setStageMode(oneShot ? "cli" : "web");
      fitCanvas();
      syncCanvasSizeToWasm();
      setKernelStatus();
      resetOutput(runtimeHeader(meta, currentRuntime));
      running = autoRunInput && autoRunInput.checked;
      if ($("runBtn")) $("runBtn").textContent = running && !oneShot ? "Pause" : "Run";
      if (typeof instance.exports.ny_web_init === "function") instance.exports.ny_web_init(stage.width, stage.height);
      if (frameTouched && !framePresented) present();
      if (!frameTouched && oneShot) refreshCliStage();
      else if (!frameTouched) drawStatusSurface("Web Ready", [meta.title, `entry: ${entry}`]);
      if (window.location.hash === "#touch-selftest") scheduleTouchSelftest(canvas);
      if (window.location.hash === "#gamepad-selftest") scheduleGamepadSelftest();
      if (running) setTimeout(() => runFrame(0.016), 0);
    } catch (err) {
      if (token !== runtimeToken || currentMeta !== meta) return;
      resetBrowserBoundary();
      document.body.classList.remove("standalone");
      setKernelStatus("Load failed", "warn");
      resetOutput([meta.id, "error", err.message]);
      if (wantsCliStage(meta, currentRuntime)) refreshCliStage();
      else drawStatusSurface("Load failed", [meta.id, err.message]);
    }
  }

  function runFrame(dt) {
    if (!currentRuntime || !currentMeta || currentRuntime.id !== currentMeta.id) return;
    const ex = currentRuntime.exports;
    try {
      frameTouched = false;
      framePresented = false;
      if (currentRuntime.asyncify) {
        if (!currentRuntime.ran && currentRuntime.entry) {
          currentRuntime.ran = true;
          ex[currentRuntime.entry]();
        }
        const scheduleAsyncResume = (baseDt) => {
          if (!currentRuntime || !currentRuntime.asyncify) return;
          const runtime = currentRuntime;
          const delay = runtime.asyncify.resumeDelay();
          const resume = (ts) => {
            if (runtime !== currentRuntime) return;
            if (!running || document.hidden) { requestAnimationFrame(resume); return; }
            const nextDt = lastTime ? Math.min(0.05, (ts - lastTime) / 1000) : baseDt;
            const _rafGap = _perf && lastTime ? (ts - lastTime) : 0;
            lastTime = ts;
            const _pf = _perf ? _perf.newFrame() : null;
            const _cpuT0 = _pf ? performance.now() : 0;
            try { runtime.asyncify.resume(nextDt); }
            catch (err) { reportRuntimeError(err); return; }
            if (runtime !== currentRuntime) return;
            const needRes = currentRuntime.asyncify.needsResume();
            if (needRes) {
              currentRuntime.asyncify.finishUnwind();
              const mr = currentRuntime.memoryRef;
              if (mr && mr._tbufCtlPtr && mr._gcBegin && mr._gcFinish) {
                ny.u8(mr);
                const u32 = mr._u32;
                const ctl = mr._tbufCtlPtr >>> 2;
                if (!u32[ctl] && webgl3d && webgl3d.frameId >= 5) {
                  mr._gcWarmupHeap = mr.heapTop || 1048576;
                  mr._youngDicts = new Map();
                  mr._youngRefDicts = new Set();
                  mr._freeDictHandles = [];
                  mr._youngDictAllocs = 0;
                  u32[ctl + 10] = mr._gcWarmupHeap >>> 0;
                  u32[ctl] = 1;
                }
                if (u32[ctl] && (u32[ctl + 1] >= 4194304 || (mr._youngDictAllocs || 0) >= 2048) && mr._heapBase && mr.asyncifyStart) {
                  mr._youngDictAllocs = 0;
                  const warmup = mr._gcWarmupHeap;
                  const asyncTop = u32[mr.asyncifyStart >>> 2];
                  const epoch = mr._gcBegin(mr._heapBase, mr.asyncifyStart + 16, asyncTop) >>> 0;
                  const dicts = globalThis.__nyWebDicts;
                  const markDictValues = (table) => {
                    let markedAny = false;
                    for (const val of table.values()) {
                      if (typeof val === "bigint" && (val & 7n) === 0n && val > 0n && val < 0x100000000n) {
                        const vp = Number(val);
                        if (vp >= warmup) {
                          mr._gcMarkPtr(vp);
                          markedAny = true;
                        }
                      }
                    }
                    return markedAny;
                  };
                  let needProp = false;
                  if (mr._youngRefDicts) {
                    for (const dp of mr._youngRefDicts) {
                      if (mr._youngDicts && mr._youngDicts.has(dp)) continue;
                      const tbl = dicts[dp];
                      if (!tbl) { mr._youngRefDicts.delete(dp); continue; }
                      if (markDictValues(tbl)) needProp = true;
                      else mr._youngRefDicts.delete(dp);
                    }
                  }
                  const scannedYoung = new Set();
                  for (let iter = 0; iter < 16; iter++) {
                    if (needProp) { mr._gcPropagate(); needProp = false; }
                    let foundNewDict = false;
                    if (mr._youngDicts && mr._youngDicts.size > 0) {
                      ny.u8(mr);
                      const u32m = mr._u32;
                      for (const dp of mr._youngDicts.keys()) {
                        if (scannedYoung.has(dp)) continue;
                        if (u32m[(dp + 4) >>> 2] === epoch) {
                          scannedYoung.add(dp);
                          foundNewDict = true;
                          const tbl = dicts[dp];
                          if (tbl && markDictValues(tbl)) needProp = true;
                        }
                      }
                    }
                    if (!foundNewDict && !needProp) break;
                  }
                  if (mr._youngDicts && mr._youngDicts.size > 0) {
                    ny.u8(mr);
                    const u32m = mr._u32;
                    for (const [dp, age] of mr._youngDicts) {
                      if (u32m[(dp + 4) >>> 2] !== epoch) {
                        mr._youngDicts.delete(dp);
                        if (mr._youngRefDicts) mr._youngRefDicts.delete(dp);
                        delete dicts[dp];
                        ny.unmarkObject(mr, dp);
                        u32m[dp >>> 2] = 0;
                        const gi = (dp + 8) >>> 2;
                        u32m[gi] = (u32m[gi] + 1) >>> 0;
                        mr._freeDictHandles.push(dp);
                      } else if (age >= 1) {
                        // Promote long-lived dict out of young scan set (only track if it holds young refs).
                        mr._youngDicts.delete(dp);
                        const tbl = dicts[dp];
                        if (tbl) {
                          for (const val of tbl.values()) {
                            if (typeof val === "bigint" && (val & 7n) === 0n && val > 0n && val < 0x100000000n && Number(val) >= warmup) {
                              mr._youngRefDicts.add(dp);
                              break;
                            }
                          }
                        }
                      } else {
                        mr._youngDicts.set(dp, age + 1);
                      }
                    }
                  }
                  mr._gcFinish();
                }
              }
            }
            if (_pf) {
              _pf.cpuMs = performance.now() - _cpuT0;
              _pf.rafMs = _rafGap;
              _perf.commitFrame(_pf);
            }
            if (needRes) {
              scheduleAsyncResume(nextDt);
            }
          };
          if (delay === Infinity) {
            currentRuntime.asyncify.waitForResume((ts) => resume(ts));
            return;
          }
          if (delay > 0) setTimeout(() => resume(performance.now()), delay);
          else requestAnimationFrame(resume);
        };
        if (currentRuntime.asyncify.needsResume()) {
          currentRuntime.asyncify.finishUnwind();
          scheduleAsyncResume(dt);
        }
      } else if (typeof ex.ny_web_frame === "function") ex.ny_web_frame(Number(dt), stage.width, stage.height);
      else if (typeof ex.ny_web_render === "function") ex.ny_web_render(stage.width, stage.height);
      else if (!currentRuntime.ran && typeof ex.ny_web_main === "function") { currentRuntime.ran = true; ex.ny_web_main(); }
      else if (!currentRuntime.ran && currentRuntime.entry && typeof ex[currentRuntime.entry] === "function") {
        currentRuntime.ran = true;
        if (currentRuntime.oneShot) {
          resetOutput(runtimeHeader(currentMeta, currentRuntime));
          appendLog("running...");
        }
        ex[currentRuntime.entry]();
        if (currentRuntime.oneShot) drawOutputSurface(currentMeta.title);
      }
      if (frameTouched && !framePresented) present();
    } catch (err) {
      reportRuntimeError(err);
    }
  }

  function reportRuntimeError(err) {
      if (err && err.nyExit) {
        resetBrowserBoundary();
        currentRuntime = null;
        setKernelStatus(err.code ? `Exited (${err.code})` : "Exited", err.code ? "warn" : "");
        (err.code ? console.error : console.log)(`program exited with code ${err.code}`);
        return;
      }
      document.body.classList.remove("standalone");
      console.error(err && err.stack ? err.stack : err);
      resetBrowserBoundary();
      currentRuntime = null;
      setKernelStatus("Error", "warn");
      resetOutput([currentMeta.id, "runtime error", err.message || err.stack]);
      if (wantsCliStage(currentMeta, currentRuntime)) refreshCliStage();
      else drawStatusSurface("Runtime Error", [err.message]);
  }

  function renderControls() {
    controls.innerHTML = "";
    ["Run once", "Reload"].forEach(label => {
      const btn = document.createElement("button");
      btn.textContent = label;
      btn.addEventListener("click", () => {
        if (label === "Reload") loadRuntime(currentMeta);
        else { if (currentRuntime) currentRuntime.ran = false; runFrame(0.016); }
      });
      controls.appendChild(btn);
    });
  }

  function selectDemo(id, writeHash = true) {
    const meta = demos.find((d) => d.id === id) || demos[0];
    if (!meta) return;
    if (writeHash) history.replaceState(null, "", `#${meta.id}`);
    currentMeta = meta;
    setStageMode(wantsCliStage(meta, null) ? "cli" : "web");
    refreshRunArgv(meta);
    $("demoArea").textContent = meta.mode;
    $("demoTitle").textContent = meta.title;
    $("demoSource").textContent = meta.source || "local file";
    document.querySelectorAll(".demo-item").forEach((b) => b.classList.toggle("active", b.dataset.id === meta.id));
    resetOutput(runtimeHeader(meta, null));
    renderControls();
    loadRuntime(meta);
  }

  async function loadLocalWasm(file) {
    if (!file || !/\.wasm$/i.test(file.name || "")) {
      canvas.dataset.localWasm = "rejected";
      return false;
    }
    try {
      const meta = {
        id: "local-" + file.name,
        title: file.name,
        source: "local file",
        area: "LOCAL",
        mode: "native",
        wasmBytes: await file.arrayBuffer(),
      };
      const existing = demos.findIndex((demo) => demo.id === meta.id);
      if (existing >= 0) demos[existing] = meta;
      else demos.push(meta);
      renderList();
      selectDemo(meta.id, false);
      canvas.dataset.localWasm = "loaded";
      return true;
    } catch (err) {
      canvas.dataset.localWasm = "error";
      resetOutput(["local wasm", "error", err && err.message ? err.message : String(err)]);
      return false;
    }
  }

  function renderAreas() {
    const areas = ["All", ...Array.from(new Set(demos.map((d) => d.area)))];
    $("areaTabs").innerHTML = areas.map(a => `<button class="area-tab" data-area="${esc(a)}">${esc(a)}</button>`).join("");
    $("areaTabs").querySelectorAll("button").forEach(b => b.addEventListener("click", () => {
      selectedArea = b.dataset.area;
      $("areaTabs").querySelectorAll("button").forEach(btn => btn.classList.toggle("active", btn.dataset.area === selectedArea));
      renderList();
    }));
    const all = $("areaTabs").querySelector('button[data-area="All"]');
    if (all) all.classList.add("active");
  }

  function renderList() {
    const items = demos.filter((d) => selectedArea === "All" || d.area === selectedArea);
    demoItems.innerHTML = items.map(d => `<button class="demo-item" data-id="${esc(d.id)}"><strong>${esc(d.title)}</strong><span>${esc(d.source || "wasm")}</span></button>`).join("");
    demoItems.querySelectorAll(".demo-item").forEach(b => b.addEventListener("click", () => selectDemo(b.dataset.id)));
    if (currentMeta) document.querySelectorAll(".demo-item").forEach(b => b.classList.toggle("active", b.dataset.id === currentMeta.id));
  }

  function loop(ts) {
    // Asyncify already owns the frame clock in resume(). A second RAF
    // updating lastTime here can turn the game's movement delta into zero.
    if (running && (!currentRuntime || (!currentRuntime.oneShot && !currentRuntime.asyncify))) {
      const dt = lastTime ? Math.min(0.05, (ts - lastTime) / 1000) : 0.016;
      const _rafGap = _perf && lastTime ? (ts - lastTime) : 0;
      lastTime = ts;
      const _pf = _perf ? _perf.newFrame() : null;
      const _cpuT0 = _pf ? performance.now() : 0;
      runFrame(dt);
      if (_pf) {
        _pf.cpuMs = performance.now() - _cpuT0;
        _pf.rafMs = _rafGap;
        _perf.commitFrame(_pf);
      }
    }
    requestAnimationFrame(loop);
  }

  const resizeTarget = $("stagePane") || canvas;
  if (typeof ResizeObserver === "function") {
    new ResizeObserver(() => fitCanvas()).observe(resizeTarget);
  } else {
    window.addEventListener("resize", fitCanvas);
  }
  window.addEventListener("orientationchange", fitCanvas);
  window.addEventListener("hashchange", () => selectDemo(window.location.hash.slice(1), false));
  const specialKeys = {
    Space: 32, Escape: 256, Enter: 257, Tab: 258, Backspace: 259, Insert: 260, Delete: 261,
    ArrowRight: 262, ArrowLeft: 263, ArrowDown: 264, ArrowUp: 265,
    PageUp: 266, PageDown: 267, Home: 268, End: 269,
    ShiftLeft: 340, ControlLeft: 341, AltLeft: 342, MetaLeft: 343,
    ShiftRight: 344, ControlRight: 345, AltRight: 346, MetaRight: 347,
  };
  function gameKey(e) {
    if (/^F([1-9]|1[0-9]|2[0-5])$/.test(e.code)) return 289 + Number(e.code.slice(1));
    if (/^Key[A-Z]$/.test(e.code)) return e.code.charCodeAt(3);
    return specialKeys[e.code] || e.keyCode || e.which || 0;
  }
  window.addEventListener("keydown", (e) => {
    if (e.target instanceof HTMLInputElement || e.target.isContentEditable) return;
    const code = gameKey(e);
    if ((standalone || e.target === canvas) && (code === 32 || (code >= 262 && code <= 269)))
      e.preventDefault();
    input.key = e.key;
    if (!input.codes.has(code)) input.pressed.add(code);
    input.codes.add(code);
    resumeAudio();
  });
  window.addEventListener("keyup", (e) => { input.codes.delete(gameKey(e)); });
  window.addEventListener("blur", clearInput);
  document.addEventListener("visibilitychange", () => {
    const visible = !document.hidden;
    canvas.dataset.visible = visible ? "1" : "0";
    if (!visible) clearInput();
  });
  document.addEventListener("fullscreenchange", refreshBrowserRequestState);
  document.addEventListener("pointerlockchange", refreshBrowserRequestState);
  canvas.dataset.visible = document.hidden ? "0" : "1";
  function updatePointer(e) {
    const r = canvas.getBoundingClientRect();
    input.mouse = [
      (e.clientX - r.left) * stage.width / Math.max(1, r.width),
      (e.clientY - r.top) * stage.height / Math.max(1, r.height),
    ];
  }
  canvas.addEventListener("mousemove", updatePointer);
  canvas.addEventListener("mousedown", (e) => {
    updatePointer(e);
    if (!input.buttons.has(e.button)) input.pressedButtons.add(e.button);
    input.buttons.add(e.button);
    resumeAudio();
  });
  canvas.addEventListener("wheel", (e) => {
    updatePointer(e);
    input.scroll[0] += e.deltaX;
    input.scroll[1] += e.deltaY;
  }, { passive: true });
  /* Touch input: map to logical stage coordinates, same scaling as the mouse. */
  function updateTouches(e) {
    const r = canvas.getBoundingClientRect();
    const sx = stage.width / Math.max(1, r.width);
    const sy = stage.height / Math.max(1, r.height);
    for (const t of e.changedTouches) {
      input.touches.set(t.identifier, [(t.clientX - r.left) * sx, (t.clientY - r.top) * sy]);
    }
  }
  canvas.addEventListener("touchstart", (e) => {
    resumeAudio();
    updateTouches(e);
    for (const t of e.changedTouches) {
      input.touchCancels.delete(t.identifier);
      input.touchStarts.add(t.identifier);
    }
  }, { passive: true });
  canvas.addEventListener("touchmove", (e) => { updateTouches(e); }, { passive: true });
  canvas.addEventListener("touchend", (e) => {
    updateTouches(e);
    for (const t of e.changedTouches) input.touches.delete(t.identifier);
  }, { passive: true });
  canvas.addEventListener("touchcancel", (e) => {
    for (const t of e.changedTouches) {
      input.touches.delete(t.identifier);
      input.touchCancels.add(t.identifier);
    }
  }, { passive: true });
  window.addEventListener("mouseup", (e) => { input.buttons.delete(e.button); });
  window.addEventListener("gamepadconnected", refreshGamepadStatus);
  window.addEventListener("gamepaddisconnected", refreshGamepadStatus);

  wasmFile.addEventListener("change", () => loadLocalWasm(wasmFile.files[0]));
  const stagePane = $("stagePane");
  if (stagePane) {
    stagePane.addEventListener("dragover", (event) => {
      if (event.dataTransfer && Array.from(event.dataTransfer.items || []).some((item) => item.kind === "file")) {
        event.preventDefault();
        event.dataTransfer.dropEffect = "copy";
        stagePane.classList.add("drop-active");
      }
    });
    stagePane.addEventListener("dragleave", (event) => {
      if (!stagePane.contains(event.relatedTarget)) stagePane.classList.remove("drop-active");
    });
    stagePane.addEventListener("drop", (event) => {
      event.preventDefault();
      stagePane.classList.remove("drop-active");
      const file = Array.from(event.dataTransfer && event.dataTransfer.files || [])
        .find((candidate) => /\.wasm$/i.test(candidate.name || ""));
      loadLocalWasm(file);
    });
  }

  $("runBtn").addEventListener("click", () => {
    running = !running;
    if (autoRunInput) autoRunInput.checked = running;
    const isOneShot = currentRuntime && currentRuntime.oneShot;
    $("runBtn").textContent = running && !isOneShot ? "Pause" : "Run";
    if (running && isOneShot) { currentRuntime.ran = false; runFrame(0.016); }
  });

  if (autoRunInput) autoRunInput.addEventListener("change", () => {
    running = autoRunInput.checked;
    const isOneShot = currentRuntime && currentRuntime.oneShot;
    $("runBtn").textContent = running && !isOneShot ? "Pause" : "Run";
  });

  $("clearBtn").addEventListener("click", () => resetOutput(currentMeta ? runtimeHeader(currentMeta, currentRuntime) : []));
  $("resetBtn").addEventListener("click", () => { if (currentMeta) loadRuntime(currentMeta); });

  window.NYTRIX_WASM_DEBUG = {
    current: () => currentMeta,
    runtime: () => currentRuntime,
    stats: () => ({
      stage: [stage.width, stage.height],
      canvas: [canvas.width, canvas.height],
      current: currentMeta ? currentMeta.id : null,
      presentCount
    })
  };

  renderAreas();
  renderList();
  initGL();
  refreshGamepadStatus();
  refreshAudioStatus();
  refreshBrowserRequestState();
  selectDemo(window.location.hash.slice(1) || (demos[0] && demos[0].id), false);
  requestAnimationFrame(loop);
})();
