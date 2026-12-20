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
  const ctx = stage.getContext("2d", { alpha: false, willReadFrequently: true });
  const dec = new TextDecoder();
  const enc = new TextEncoder();
  const ENTRY_ORDER = ["ny_web_frame", "ny_web_render", "ny_web_main", "main", "_ny_top_entry"];
  const NATIVE_ENTRY = "_ny_top_entry";
  const NY_TRUE = 8n;
  const NY_FALSE = 2n;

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

  function setStageSize(w = canvas.width || 1280, h = canvas.height || 720) {
    if (stage.width !== w) stage.width = w;
    if (stage.height !== h) stage.height = h;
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
    for (const item of assets) {
      const path = typeof item === "string" ? item : String(item && item.path || "");
      if (!path) continue;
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
      const base = path.split("/").pop();
      if (base && base !== path) assetCache.set(base, bytes);
      if (item && item.preload !== false && /\.(ttf|otf|woff2?)$/i.test(path) && typeof FontFace !== "undefined") {
        const family = `ny-${nextFontId++}`;
        const face = new FontFace(family, bytes.buffer);
        await face.load();
        document.fonts.add(face);
        assetFonts.set(path, { family, size: 0 });
        if (base && base !== path) assetFonts.set(base, { family, size: 0 });
      }
    }
    canvas.dataset.assetsLoaded = String(loadedAssetCount);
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

  function fitCanvas() {
    if (currentRuntime && currentRuntime.ran && stage.width > 1 && stage.height > 1) return;
    const host = canvas.parentElement;
    let rect = canvas.getBoundingClientRect();
    if (host) {
      const hr = host.getBoundingClientRect();
      const cs = getComputedStyle(host);
      const px = (parseFloat(cs.paddingLeft) || 0) + (parseFloat(cs.paddingRight) || 0);
      const py = (parseFloat(cs.paddingTop) || 0) + (parseFloat(cs.paddingBottom) || 0);
      rect = { width: Math.max(1, hr.width - px), height: Math.max(1, hr.height - py) };
    }
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    const w = Math.max(1, Math.floor(rect.width * dpr));
    const h = Math.max(1, Math.floor(rect.height * dpr));
    if (canvas.width !== w || canvas.height !== h) {
      canvas.width = w;
      canvas.height = h;
      if (gl) gl.viewport(0, 0, w, h);
    }
    if (stage.width !== w) stage.width = w;
    if (stage.height !== h) stage.height = h;
    canvas.dataset.canvasSize = `${w}x${h}`;
    canvas.dataset.framebuffer = `${stage.width}x${stage.height}`;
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
    const s = gl.createShader(type);
    gl.shaderSource(s, source);
    gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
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
    const buf = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, buf);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, -1, 1, 1, -1, 1, 1]), gl.STATIC_DRAW);
    const loc = gl.getAttribLocation(program, "p");
    gl.enableVertexAttribArray(loc);
    gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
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
      in vec3 p; uniform vec3 origin; uniform vec3 camera; uniform float scale; uniform float aspect; uniform float angle;
      void main(){ float c=cos(angle), s=sin(angle); vec3 q=vec3(c*p.x+s*p.z,p.y,-s*p.x+c*p.z)*scale+origin;
        q-=camera; gl_Position=vec4((q.x/-q.z)*1.8/aspect,(q.y/-q.z)*1.8,(-q.z-0.1)/12.0,1.0); }`);
    const fs = shader(gl.FRAGMENT_SHADER, `#version 300 es
      precision mediump float; uniform vec4 color; out vec4 outColor; void main(){ outColor=color; }`);
    const prog = gl.createProgram();
    gl.attachShader(prog, vs); gl.attachShader(prog, fs); gl.linkProgram(prog);
    if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(prog));
    const points = new Float32Array([
      -1,-1, 1, 1,-1, 1, 1, 1, 1, -1,-1, 1, 1, 1, 1, -1, 1, 1,
       1,-1,-1,-1,-1,-1,-1, 1,-1, 1,-1,-1,-1, 1,-1, 1, 1,-1,
      -1,-1,-1,-1,-1, 1,-1, 1, 1,-1,-1,-1,-1, 1, 1,-1, 1,-1,
       1,-1, 1, 1,-1,-1, 1, 1,-1, 1,-1, 1, 1, 1,-1, 1, 1, 1,
      -1, 1, 1, 1, 1, 1, 1, 1,-1,-1, 1, 1, 1, 1,-1,-1, 1,-1,
      -1,-1,-1, 1,-1,-1, 1,-1, 1,-1,-1,-1, 1,-1, 1,-1,-1, 1,
    ]);
    const buffer = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, buffer); gl.bufferData(gl.ARRAY_BUFFER, points, gl.STATIC_DRAW);
    return { prog, buffer, pos: gl.getAttribLocation(prog, "p"), origin: gl.getUniformLocation(prog, "origin"), camera: gl.getUniformLocation(prog, "camera"),
      scale: gl.getUniformLocation(prog, "scale"), aspect: gl.getUniformLocation(prog, "aspect"),
      angle: gl.getUniformLocation(prog, "angle"), color: gl.getUniformLocation(prog, "color"),
      cameraPosition: [0, 0, 4], active: false, drawn: false };
  }

  function beginWebgl3d() {
    if (!gl || !webgl3d) return false;
    webgl3d.active = true;
    webgl3d.drawn = true;
    ctx.clearRect(0, 0, stage.width, stage.height);
    gl.viewport(0, 0, canvas.width, canvas.height);
    gl.enable(gl.DEPTH_TEST);
    gl.depthFunc(gl.LEQUAL);
    gl.clearColor(0, 0, 0, 1);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    return true;
  }

  function drawCube(x, y, z, size, channels) {
    if (!gl || !webgl3d || !webgl3d.active) return false;
    gl.useProgram(webgl3d.prog); gl.bindBuffer(gl.ARRAY_BUFFER, webgl3d.buffer);
    gl.enableVertexAttribArray(webgl3d.pos); gl.vertexAttribPointer(webgl3d.pos, 3, gl.FLOAT, false, 0, 0);
    gl.uniform3f(webgl3d.origin, x, y, z); gl.uniform1f(webgl3d.scale, Math.max(0.001, Number(size) || 1));
    gl.uniform3fv(webgl3d.camera, webgl3d.cameraPosition);
    gl.uniform1f(webgl3d.aspect, Math.max(1, canvas.width) / Math.max(1, canvas.height));
    gl.uniform1f(webgl3d.angle, performance.now() * 0.0007);
    gl.uniform4f(webgl3d.color, channels[0], channels[1], channels[2], channels[3]);
    const translucent = channels[3] < 0.999;
    if (translucent) {
      gl.enable(gl.BLEND);
      gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
      gl.depthMask(false);
    }
    gl.drawArrays(gl.TRIANGLES, 0, 36);
    if (translucent) {
      gl.depthMask(true);
      gl.disable(gl.BLEND);
      canvas.dataset.webgl3dAlpha = "1";
    }
    canvas.dataset.framePixels = "1";
    canvas.dataset.webgl3d = "1";
    return true;
  }

  function present() {
    setStageMode("web");
    if (!ctx) return;
    if (!gl || gl.isContextLost()) {
      canvas.style.backgroundImage = `url("${stage.toDataURL("image/png")}")`;
      canvas.style.backgroundSize = "100% 100%";
      canvas.style.backgroundRepeat = "no-repeat";
      return;
    }
    const overlay3d = webgl3d && webgl3d.drawn;
    if (overlay3d) webgl3d.drawn = false;
    canvas.style.backgroundImage = "none";
    try {
      gl.useProgram(program);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, tex);
      const frame = ctx.getImageData(0, 0, stage.width, stage.height);
      if (!canvas.dataset.framePixels) {
        for (let i = 0; i < frame.data.length; i += 4) {
          if (frame.data[i] || frame.data[i + 1] || frame.data[i + 2]) {
            canvas.dataset.framePixels = "1";
            break;
          }
        }
      }
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, stage.width, stage.height, 0, gl.RGBA, gl.UNSIGNED_BYTE, frame.data);
      if (overlay3d) {
        gl.disable(gl.DEPTH_TEST);
        gl.enable(gl.BLEND);
        gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
      } else {
        gl.disable(gl.BLEND);
        gl.clearColor(0, 0, 0, 1);
        gl.clear(gl.COLOR_BUFFER_BIT);
      }
      gl.drawArrays(gl.TRIANGLES, 0, 6);
      if (overlay3d) gl.disable(gl.BLEND);
      presentCount++;
      canvas.dataset.presented = String(presentCount);
    } catch (_) { setStatus("webglStatus", "WebGL lost", "warn"); }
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

  const ny = {

    ptr(v) { return typeof v === "bigint" ? Number(v) : Number(v || 0); },
    markObject(memoryRef, p) {
      if (memoryRef) {
        if (!memoryRef.managedObjects) memoryRef.managedObjects = new Set();
        memoryRef.managedObjects.add(Number(p));
      }
      return p;
    },
    int(v) {
      if (typeof v !== "bigint") return Number(v || 0);
      const x = BigInt.asIntN(64, v);
      return Number((x & 1n) === 1n ? (x >> 1n) : x);
    },
    tag(v) { return (BigInt(Math.trunc(Number(v) || 0)) << 1n) | 1n; },
    bool(v) { return v ? NY_TRUE : NY_FALSE; },
    u8(memoryRef) { return new Uint8Array((memoryRef.memory || fallbackMemory).buffer); },
    tagof(memoryRef, value) {
      const v = BigInt.asIntN(64, BigInt(value || 0));
      if ((v & 1n) === 1n) return 0n;
      const p = Number(v);
      if (p <= 8 || p > (memoryRef.memory || fallbackMemory).buffer.byteLength) return 0n;
      const tbuf = globalThis.__nyWebTbufs && globalThis.__nyWebTbufs[p];
      if (tbuf) return tbuf.isTuple ? 103n : 100n;
      if (!memoryRef.managedObjects || !memoryRef.managedObjects.has(p)) return 0n;
      return new DataView(ny.u8(memoryRef).buffer).getBigInt64(p - 8, true);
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
      if (n <= 0 && p > 16) {
        try {
          const taggedLen = new DataView(ny.u8(memoryRef).buffer).getBigInt64(p - 16, true);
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
      const mem = memoryRef.memory || fallbackMemory;
      const n = Math.max(1, Number(bytes || 0));
      let p = memoryRef.heapTop || 1048576;
      p = (p + 15) & ~15;
      if (memoryRef.asyncifyStart && p < memoryRef.asyncifyEnd &&
          p + n > memoryRef.asyncifyStart) {
        p = (memoryRef.asyncifyEnd + 15) & ~15;
      }
      const next = p + n;
      if (next >= mem.buffer.byteLength) {
        const need = Math.ceil((next - mem.buffer.byteLength) / 65536);
        try { mem.grow(Math.max(1, need)); } catch (_) { return 0; }
      }
      memoryRef.heapTop = next;
      if (!memoryRef.allocSizes) memoryRef.allocSizes = new Map();
      memoryRef.allocSizes.set(p, n);
      return p;
    },
    writeI64(memoryRef, off, value) {
      new DataView(ny.u8(memoryRef).buffer).setBigInt64(Number(off), BigInt.asIntN(64, BigInt(value || 0)), true);
    },
    readI64(memoryRef, off) {
      const p = Number(off);
      if (p < 0 || p + 8 > (memoryRef.memory || fallbackMemory).buffer.byteLength) return 0n;
      return new DataView(ny.u8(memoryRef).buffer).getBigInt64(p, true);
    },
    string(memoryRef, text) {
      const bytes = enc.encode(String(text ?? ""));
      const p = ny.alloc(memoryRef, bytes.length + 17) + 16;
      const mem = ny.u8(memoryRef);
      const view = new DataView(mem.buffer);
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
      const view = new DataView(mem.buffer);
      view.setBigInt64(p - 16, BigInt((bytes.length << 1) | 1), true);
      view.setBigInt64(p - 8, 120n, true);
      mem.set(bytes, p);
      mem[p + bytes.length] = 0;
      ny.markObject(memoryRef, p);
      return BigInt(p);
    },
    list(memoryRef, cap) {
      const n = Math.max(0, Math.trunc(Number(cap) || 0));
      const capacity = Math.max(8, n);
      const p = ny.alloc(memoryRef, Math.max(32, capacity * 8 + 32)) + 16;
      ny.u8(memoryRef).fill(0, p, p + capacity * 8);
      globalThis.__nyWebTbufs ||= Object.create(null);
      globalThis.__nyWebTbufs[p] = {
        ptr: p, count: 0, capacity, stride: 8, memCapacity: capacity, values: []
      };
      return BigInt(p);
    },
    listLen(memoryRef, list) {
      const p = ny.ptr(list);
      if (p <= 0) return 0;
      const table = globalThis.__nyWebTbufs && globalThis.__nyWebTbufs[p];
      if (table) return table.count;
      const v = ny.readI64(memoryRef, p);
      return (v & 1n) === 1n ? Number(v >> 1n) : Number(v);
    },
    listCap(memoryRef, list) {
      const p = ny.ptr(list);
      if (p <= 0) return 0;
      const table = globalThis.__nyWebTbufs && globalThis.__nyWebTbufs[p];
      if (table) return table.capacity || table.count;
      const v = ny.readI64(memoryRef, p + 8);
      return (v & 1n) === 1n ? Number(v >> 1n) : Number(v);
    },
    listSetLen(memoryRef, list, len) {
      const p = ny.ptr(list);
      if (p <= 0) return 0n;
      const tagged = ny.tag(ny.int(len));
      const table = globalThis.__nyWebTbufs && globalThis.__nyWebTbufs[p];
      if (table) {
        table.count = Math.max(0, ny.int(len));
        while (table.values.length < table.count) table.values.push(0n);
        return tagged;
      }
      ny.writeI64(memoryRef, p, tagged);
      return tagged;
    },
    listGet(memoryRef, list, idx, fallback = 0n) {
      const p = ny.ptr(list);
      const i = ny.int(idx);
      if (p <= 0) return fallback || 0n;
      const table = globalThis.__nyWebTbufs && globalThis.__nyWebTbufs[p];
      if (table) {
        if (i < 0 || i >= table.count) return fallback || 0n;
        const raw = i < (table.memCapacity || 0) ? ny.readI64(memoryRef, p + i * 8) : BigInt(table.values[i] || 0n);
        const v = BigInt.asIntN(64, raw);
        if (v === 0n) return 1n;
        const u = BigInt.asUintN(64, v);
        const pointer = Number(v);
        if (u >= 4096n) {
          if (globalThis.__nyWebTbufs[pointer] || globalThis.__nyWebDicts[pointer]) return v;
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
      const table = globalThis.__nyWebTbufs && globalThis.__nyWebTbufs[p];
      if (table) {
        let stored = BigInt.asIntN(64, BigInt(value || 0));
        if ((stored & 1n) === 1n) stored >>= 1n;
        if (i < (table.memCapacity || 0)) ny.writeI64(memoryRef, p + i * 8, stored);
        while (table.values.length <= i) table.values.push(0n);
        table.values[i] = stored;
        table.count = Math.max(table.count, i + 1);
        return value || 0n;
      }
      ny.writeI64(memoryRef, p + 16 + i * 8, value);
      return value || 0n;
    },
    listAppend(memoryRef, list, value) {
      const p = ny.ptr(list);
      if (p <= 0) return list;
      const table = globalThis.__nyWebTbufs && globalThis.__nyWebTbufs[p];
      if (table) {
        const at = table.count++;
        let stored = BigInt.asIntN(64, BigInt(value || 0));
        if ((stored & 1n) === 1n) stored >>= 1n;
        table.values[at] = stored;
        if (at < (table.memCapacity || 0)) ny.writeI64(memoryRef, p + at * 8, stored);
        table.capacity = Math.max(table.capacity || 0, table.count);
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
      const view = new DataView(ny.u8(memoryRef).buffer);
      view.setBigInt64(p - 8, 110n, true);
      view.setBigInt64(p, BigInt.asIntN(64, BigInt(bits)), true);
      ny.markObject(memoryRef, p);
      return BigInt(p);
    },
    fltBits(memoryRef, value) {
      const v = BigInt.asIntN(64, BigInt(value || 0));
      if ((v & 1n) === 1n) {
        const buf = new ArrayBuffer(8);
        const view = new DataView(buf);
        view.setFloat64(0, Number(v >> 1n), true);
        return view.getBigInt64(0, true);
      }
      const p = Number(v);
      if (p > 0 && p + 8 <= (memoryRef.memory || fallbackMemory).buffer.byteLength) {
        return new DataView(ny.u8(memoryRef).buffer).getBigInt64(p, true);
      }
      return 0n;
    },
    flt(memoryRef, value) {
      const bits = ny.fltBits(memoryRef, value);
      const buf = new ArrayBuffer(8);
      const view = new DataView(buf);
      view.setBigInt64(0, bits, true);
      return view.getFloat64(0, true);
    },
    fltFromNumber(memoryRef, value) {
      const buf = new ArrayBuffer(8);
      const view = new DataView(buf);
      view.setFloat64(0, Number(value) || 0, true);
      return ny.fltBox(memoryRef, view.getBigInt64(0, true));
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
        const source = ny.ptr(pixels);
        const w = Math.max(1, ny.int(width));
        const h = Math.max(1, ny.int(height));
        const bytes = ny.u8(memoryRef);
        const rgba = new Uint8ClampedArray(bytes.subarray(source, source + w * h * 4));
        const image = new ImageData(rgba, w, h);
        const scratch = document.createElement("canvas");
        scratch.width = w;
        scratch.height = h;
        const sctx = scratch.getContext("2d");
        sctx.putImageData(image, 0, 0);
        ctx.setTransform(1, 0, 0, 1, 0, 0);
        ctx.clearRect(0, 0, ctx.canvas.width, ctx.canvas.height);
        ctx.drawImage(scratch, 0, 0, ctx.canvas.width, ctx.canvas.height);
        framePresented = true;
        present();
        return 0n;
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
      "core.os.render.viewer.geometry.matrix.mat4_identity": () => ny.tag(0),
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
        if (webgl3d) webgl3d.cameraPosition = [Number(x) || 0, Number(y) || 0, Number(z) || 0];
        return bool(beginWebgl3d());
      },
      "core.os.render.end_mode_3d": () => { if (webgl3d) webgl3d.active = false; return NY_TRUE; },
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
        framePresented = true;
        present();
        if (asyncifyRef.controller) {
          if (asyncifyRef.controller.rewinding()) asyncifyRef.controller.finishRewind();
          else asyncifyRef.controller.yieldFrame();
        }
        return 0n;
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
    const virtualFiles = new Map();
    const webSockets = new Map();
    const mutexes = new Set();
    let nextMutex = 0x70000000;
    let nextWebSocket = 1;
    const persistedPrefix = "nytrix.vfs.";
    const persistedDirPrefix = "nytrix.vfs.dir.";
    let nextVirtualFd = 0x10000;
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
    const runtimeCString = (value) => {
      const p = ny.ptr(value);
      if (p <= 0) return "";
      const bytes = ny.u8(memoryRef);
      let end = p;
      while (end < bytes.length && bytes[end] !== 0) end++;
      return dec.decode(bytes.subarray(p, end));
    };
    const runtimeText = (value) => {
      const tag = ny.tagof(memoryRef, value);
      return tag === 120n || tag === 121n
        ? ny.text(memoryRef, value, 0)
        : runtimeCString(value);
    };
    const webDictKey = (key) => {
      const tag = ny.tagof(memoryRef, key);
      if (tag === 120n || tag === 121n) return ny.text(memoryRef, key, 0);
      const v = BigInt.asIntN(64, BigInt(key || 0));
      if ((v & 1n) === 1n) return v >> 1n;
      return runtimeCString(key);
    };
    const boxScalarWord = (raw, zeroIsNil) => {
      const v = BigInt.asIntN(64, BigInt(raw || 0));
      if (v === 0n) return zeroIsNil ? 0n : 1n;
      const u = BigInt.asUintN(64, v);
      const pointer = Number(v);
      if (u >= 4096n) {
        if (globalThis.__nyWebTbufs[pointer] || globalThis.__nyWebDicts[pointer]) return v;
        if ((v & 1n) === 0n && ny.tagof(memoryRef, v) !== 0n) return v;
      }
      return BigInt.asIntN(64, (v << 1n) | 1n);
    };
    const tbufBoxWord = (raw) => boxScalarWord(raw, true);
    const tbufReadValue = (entry, at) => {
      if (!entry || at < 0 || at >= entry.count) return null;
      const stride = entry.stride || 8;
      if (stride >= 24) {
        if (at < (entry.memCapacity || 0)) {
          const base = entry.ptr + at * stride;
          const value = ny.readI64(memoryRef, base);
          const tag = ny.readI64(memoryRef, base + 16);
          if (tag === 0n) return boxScalarWord(value, true);
          if (tag === 110n) return ny.tagof(memoryRef, value) === 110n ? value : ny.fltBox(memoryRef, value);
          if (tag === 120n || tag === 121n) return ny.string(memoryRef, runtimeCString(value));
          if (tag === 1n || tag === 3n) return boxScalarWord(value, false);
          return value;
        }
        if (at < entry.values.length) return BigInt(entry.values[at] || 0n);
        return null;
      }
      if (at < (entry.memCapacity || 0)) return boxScalarWord(ny.readI64(memoryRef, entry.ptr + at * stride), false);
      if (at < entry.values.length) return boxScalarWord(entry.values[at] || 0n, false);
      return null;
    };
    const tbufWriteValue = (p, entry, at, value, alreadyRaw = false) => {
      if (!entry || at < 0) return;
      const stride = entry.stride || 8;
      if (stride >= 24) {
        entry.values[at] = value;
        if (at < (entry.memCapacity || 0)) {
          const base = p + at * stride;
          const tag = ny.tagof(memoryRef, value);
          ny.writeI64(memoryRef, base, value);
          ny.writeI64(memoryRef, base + 8, 0n);
          ny.writeI64(memoryRef, base + 16, tag === 120n || tag === 121n ? 121n : 0n);
        }
        return;
      }
      let stored = BigInt.asIntN(64, BigInt(value || 0));
      if (!alreadyRaw && (stored & 1n) === 1n) stored >>= 1n;
      entry.values[at] = stored;
      if (at < (entry.memCapacity || 0)) ny.writeI64(memoryRef, p + at * stride, stored);
    };
    const webListLen = (lst) => {
      const table = globalThis.__nyWebTbufs[ny.ptr(lst)];
      if (table) return table.count;
      return ny.listLen(memoryRef, lst);
    };
    const webListGet = (lst, idx, fallback = 0n) => {
      const table = globalThis.__nyWebTbufs[ny.ptr(lst)];
      if (table) {
        const at = ny.int(idx);
        const found = tbufReadValue(table, at);
        return found === null ? fallback : found;
      }
      return ny.listGet(memoryRef, lst, idx, fallback);
    };
    const webListGetRaw = (lst, idx, fallback = 0n) => {
      const p = ny.ptr(lst);
      const table = globalThis.__nyWebTbufs[p];
      if (!table) return webListGet(lst, idx, fallback);
      let i = Number(BigInt.asIntN(64, BigInt(idx || 0)));
      if (i < 0) i += table.count;
      if (i < 0 || i >= table.count) return fallback;
      const stride = table.stride || 8;
      if (stride >= 24) {
        if (i < (table.memCapacity || 0)) {
          const base = p + i * stride;
          const value = ny.readI64(memoryRef, base);
          const tag = ny.readI64(memoryRef, base + 16);
          if (tag === 110n) return ny.tagof(memoryRef, value) === 110n ? value : ny.fltBox(memoryRef, value);
          if (tag === 120n || tag === 121n) return ny.string(memoryRef, runtimeCString(value));
          return value;
        }
        return BigInt(table.values[i] || 0n);
      }
      if (i < (table.memCapacity || 0)) return ny.readI64(memoryRef, p + i * stride);
      return BigInt(table.values[i] || 0n);
    };
    const webListSet = (lst, idx, value) => {
      const p = ny.ptr(lst);
      const table = globalThis.__nyWebTbufs[p];
      if (table) {
        const at = ny.int(idx);
        if (at >= 0 && at < (table.capacity || table.count)) {
          tbufWriteValue(p, table, at, value);
          table.count = Math.max(table.count, at + 1);
        }
        return value;
      }
      return ny.listSet(memoryRef, lst, idx, value);
    };
    const webListSetLen = (lst, n) => {
      const table = globalThis.__nyWebTbufs[ny.ptr(lst)];
      if (table) {
        const count = Math.max(0, ny.int(n));
        table.count = count;
        while (table.values.length < count) table.values.push(0n);
        return ny.tag(count);
      }
      return ny.listSetLen(memoryRef, lst, n);
    };
    const webListAppend = (lst, val) => {
      const p = ny.ptr(lst);
      const table = globalThis.__nyWebTbufs[p];
      if (table) {
        const at = table.count++;
        tbufWriteValue(p, table, at, val);
        table.capacity = Math.max(table.capacity || 0, table.count);
        return lst;
      }
      return ny.listAppend(memoryRef, lst, val);
    };
    const newWebTbufFromValues = (values, stride = 8) => {
      const count = values.length;
      const capacity = Math.max(8, count);
      const p = ny.alloc(memoryRef, Math.max(32, capacity * stride + 32)) + 16;
      ny.u8(memoryRef).fill(0, p, p + capacity * stride);
      const entry = { ptr: p, count, capacity, stride, memCapacity: capacity, values: values.slice() };
      globalThis.__nyWebTbufs[p] = entry;
      for (let i = 0; i < count; i++) tbufWriteValue(p, entry, i, values[i]);
      return BigInt(p);
    };
    const webDictKeyWord = (key) => {
      if (typeof key === "string") return ny.string(memoryRef, key);
      return BigInt.asIntN(64, (BigInt(key) << 1n) | 1n);
    };
    const registerWebTbuf = (buffer) => {
      const p = ny.ptr(buffer);
      if (p <= 32 || globalThis.__nyWebTbufs[p]) return;
      try {
        const view = new DataView(ny.u8(memoryRef).buffer);
        if (view.getBigInt64(p - 32, true) !== 0x4e59544255464d47n) return;
        const count = Number(view.getBigInt64(p - 24, true));
        const stride = Number(view.getBigInt64(p - 16, true));
        const capacity = Number(view.getBigInt64(p - 8, true));
        const values = [];
        for (let i = 0; i < count; i++) values.push(view.getBigInt64(p + i * stride, true));
        globalThis.__nyWebTbufs[p] = { ptr: p, count, capacity, stride, memCapacity: count, values, isStatic: true };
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
    const runtimeCstrLen = (value) => {
      const tag = ny.tagof(memoryRef, value);
      if (tag === 120n || tag === 121n) {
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
      const path = String(value || "").replaceAll("\\", "/");
      return path.startsWith("./") ? path.slice(2) : path;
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
    const storedBytes = (path) => {
      try {
        if (!window.localStorage) return null;
        const value = window.localStorage.getItem(persistedPrefix + path);
        return value == null ? null : base64Bytes(value);
      } catch (_) { return null; }
    };
    const persistBytes = (path, bytes) => {
      try {
        if (!window.localStorage) return false;
        let binary = "";
        for (let i = 0; i < bytes.length; i += 0x8000) {
          binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
        }
        window.localStorage.setItem(persistedPrefix + path, btoa(binary));
        return true;
      } catch (_) { return false; }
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
    const virtualBytes = (path) => storedBytes(path) || assetBytes(path);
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
      const handle = virtualFiles.get(ny.int(fd));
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
    const virtualWriteRaw = (fd, ptr, len, off) => {
      const handle = virtualFiles.get(Number(BigInt.asIntN(64, BigInt(fd || 0))));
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
    const newWebDict = () => {
      const base = ny.alloc(memoryRef, 32);
      const handle = base + 16;
      ny.writeI64(memoryRef, handle - 16, ny.tag(0));
      ny.writeI64(memoryRef, handle - 8, 101n);
      globalThis.__nyWebDicts[handle] = new Map();
      ny.markObject(memoryRef, handle);
      return BigInt(handle);
    };
    return {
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
      rt_malloc: (size) => {
        const n = Math.max(0, ny.int(size));
        const base = ny.alloc(memoryRef, Math.max(1, n) + 16);
        globalThis.__nyRuntimeAllocSizes ||= new Map();
        globalThis.__nyRuntimeAllocSizes.set(base + 16, n);
        return BigInt(base + 16);
      },
      rt_malloc_i64: (size) => {
        const n = Number(BigInt.asIntN(64, BigInt(size || 0)));
        if (n < 0) return 0n;
        const base = ny.alloc(memoryRef, Math.max(1, n) + 16);
        globalThis.__nyRuntimeAllocSizes ||= new Map();
        globalThis.__nyRuntimeAllocSizes.set(base + 16, n);
        return BigInt(base + 16);
      },
      rt_ptr_add_i64: (pointer, offset) => BigInt.asIntN(64, BigInt(pointer || 0) + BigInt(offset || 0)),
      rt_copy_mem_raw: (destination, source, length) => {
        const mem = ny.u8(memoryRef);
        const dst = Number(BigInt.asIntN(64, BigInt(destination || 0)));
        const src = Number(BigInt.asIntN(64, BigInt(source || 0)));
        const n = Math.max(0, Number(BigInt.asIntN(64, BigInt(length || 0))));
        if (dst >= 0 && src >= 0 && dst + n <= mem.length && src + n <= mem.length)
          mem.set(mem.slice(src, src + n), dst);
        return BigInt(destination || 0);
      },
      rt_result_ok: (value) => result(104, value),
      rt_result_err: (value) => result(105, value),
      rt_result_unwrap_raw: (value) => {
        const pointer = ny.ptr(value);
        return pointer > 0 ? runtimeAnyToI64(ny.readI64(memoryRef, pointer)) : 0n;
      },
      rt_web_present_rgba: (pixels, width, height) => {
        const source = ny.ptr(pixels);
        const w = Math.max(1, ny.int(width));
        const h = Math.max(1, ny.int(height));
        const bytes = ny.u8(memoryRef);
        const rgba = new Uint8ClampedArray(bytes.subarray(source, source + w * h * 4));
        const image = new ImageData(rgba, w, h);
        const scratch = document.createElement("canvas");
        scratch.width = w;
        scratch.height = h;
        scratch.getContext("2d").putImageData(image, 0, 0);
        ctx.setTransform(1, 0, 0, 1, 0, 0);
        ctx.clearRect(0, 0, ctx.canvas.width, ctx.canvas.height);
        ctx.drawImage(scratch, 0, 0, ctx.canvas.width, ctx.canvas.height);
        framePresented = true;
        canvas.dataset.framePixels = "1";
        present();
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
        const table = globalThis.__nyWebDicts[ny.ptr(value)];
        if (table) {
          const name = webDictKey(key);
          return table.has(name) ? table.get(name) : fallback;
        }
        const index = runtimeAnyToI64(key);
        const tbuf = globalThis.__nyWebTbufs[ny.ptr(value)];
        if (tbuf) {
          const i = Number(index);
          const at = i < 0 ? tbuf.count + i : i;
          const found = tbufReadValue(tbuf, at);
          return found === null ? fallback : found;
        }
        return ny.listGet(memoryRef, value, ny.tag(Number(index)), fallback);
      },
      rt_value_index_read_tagged: (value, key, fallback = 0n) => {
        const table = globalThis.__nyWebDicts[ny.ptr(value)];
        if (table) return table.has(webDictKey(key)) ? table.get(webDictKey(key)) : fallback;
        const index = runtimeAnyToI64(key);
        const tbuf = globalThis.__nyWebTbufs[ny.ptr(value)];
        if (tbuf) {
          const at = Number(index);
          const resolved = at < 0 ? tbuf.count + at : at;
          const found = tbufReadValue(tbuf, resolved);
          return found === null ? fallback : found;
        }
        return ny.listGet(memoryRef, value, ny.tag(Number(index)), fallback);
      },
      rt_value_set_tagged: (value, key, item) => {
        const table = globalThis.__nyWebDicts[ny.ptr(value)];
        if (table) {
          table.set(webDictKey(key), item);
          return value;
        }
        const tbuf = globalThis.__nyWebTbufs[ny.ptr(value)];
        if (tbuf) {
          const i = Number(runtimeAnyToI64(key));
          if (i >= 0 && i < (tbuf.capacity || tbuf.count)) {
            tbufWriteValue(ny.ptr(value), tbuf, i, item);
            tbuf.count = Math.max(tbuf.count, i + 1);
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
      rt_ffi_untag_ptr: (value) => BigInt.asIntN(64, BigInt(value || 0)),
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
          const at = i < 0 ? tbuf.count + i : i;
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
      rt_realloc: (pointer, size) => {
        const n = Math.max(0, ny.int(size));
        const old = ny.ptr(pointer);
        const base = ny.alloc(memoryRef, Math.max(1, n) + 16);
        const p = base + 16;
        globalThis.__nyRuntimeAllocSizes ||= new Map();
        const oldSize = old > 0 ? (globalThis.__nyRuntimeAllocSizes.get(old) || 0) : 0;
        if (old > 0 && oldSize > 0) {
          const bytes = ny.u8(memoryRef);
          bytes.set(bytes.slice(old, old + Math.min(oldSize, n)), p);
        }
        globalThis.__nyRuntimeAllocSizes.set(p, n);
        return BigInt(p);
      },
      rt_free: () => 0n,
      rt_free_temp_guard1: () => 0n,
      rt_free_temp_guard2: () => 0n,
      rt_free_temp_guard3: () => 0n,
      rt_free_temp_loop: () => 0n,
      rt_heap_collect_raw: () => ny.tag(0),
      rt_alloc_string: (value) => ny.string(memoryRef, runtimeCString(value)),
      rt_cstr_to_str: (value) => {
        const x = BigInt.asIntN(64, BigInt(value || 0));
        if (x === 0n) return 0n;
        const tag = ny.tagof(memoryRef, x);
        if (tag === 120n || tag === 121n) return x;
        return ny.string(memoryRef, runtimeCString(x));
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
      rt_env_get: () => 0n,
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
      rt_len_strict: (value) => {
        const p = ny.ptr(value);
        if (globalThis.__nyWebDicts[p]) return ny.tag(globalThis.__nyWebDicts[p].size);
        const tag = ny.tagof(memoryRef, value);
        if (tag === 100n) { const table = globalThis.__nyWebTbufs[p]; return ny.tag(table ? table.count : ny.listLen(memoryRef, value)); }
        if (tag === 120n || tag === 121n) {
          const hdr = ny.readI64(memoryRef, p - 16);
          const len = (hdr & 1n) === 1n ? Number(hdr >> 1n) : Number(hdr);
          return ny.tag(len);
        }
        return ny.tag(0);
      },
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
      rt_len: (value) => {
        const p = ny.ptr(value);
        if (globalThis.__nyWebDicts[p]) return ny.tag(globalThis.__nyWebDicts[p].size);
        const tag = ny.tagof(memoryRef, value);
        if (tag === 100n) { const table = globalThis.__nyWebTbufs[p]; return ny.tag(table ? table.count : ny.listLen(memoryRef, value)); }
        if (tag === 120n || tag === 121n) {
          const hdr = ny.readI64(memoryRef, p - 16);
          const len = (hdr & 1n) === 1n ? Number(hdr >> 1n) : Number(hdr);
          return ny.tag(len);
        }
        return ny.tag(0);
      },
      rt_dict_new_raw: newWebDict,
      rt_dict_new_internal_raw: newWebDict,
      rt_dict_get_str_raw: (dict, key, fallback = 0n) => {
        const table = globalThis.__nyWebDicts[ny.ptr(dict)];
        if (!table) return fallback;
        const name = webDictKey(key);
        return table.has(name) ? table.get(name) : fallback;
      },
      rt_dict_get_raw: (dict, key, fallback = 0n) => {
        const p = ny.ptr(dict);
        const table = globalThis.__nyWebDicts[p];
        if (table) {
          const name = webDictKey(key);
          return table.has(name) ? table.get(name) : fallback;
        }
        const tbuf = globalThis.__nyWebTbufs[p];
        if (tbuf) {
          const k = webDictKey(key);
          const i = typeof k === "number" ? k : Number(runtimeAnyToI64(key));
          const at = i < 0 ? tbuf.count + i : i;
          if (at < 0 || at >= tbuf.count) return fallback;
          const found = tbufReadValue(tbuf, at);
          return found === null ? fallback : found;
        }
        return fallback;
      },
      rt_dict_delete_raw: (dict, key) => {
        const table = globalThis.__nyWebDicts[ny.ptr(dict)];
        if (table) table.delete(webDictKey(key));
        return dict;
      },
      rt_dict_delete_str_raw: (dict, key) => {
        const table = globalThis.__nyWebDicts[ny.ptr(dict)];
        if (table) table.delete(webDictKey(key));
        return dict;
      },
      rt_dict_clone_raw: (dict) => {
        const source = globalThis.__nyWebDicts[ny.ptr(dict)];
        if (!source) return dict;
        const out = newWebDict();
        const table = globalThis.__nyWebDicts[ny.ptr(out)];
        for (const [k, v] of source) table.set(k, v);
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
        const table = globalThis.__nyWebDicts[ny.ptr(container)];
        if (table) return ny.bool(table.has(webDictKey(item)));
        const tag = ny.tagof(memoryRef, container);
        if (tag === 120n || tag === 121n)
          return ny.bool(ny.text(memoryRef, container, 0).includes(ny.valueToString(memoryRef, item)));
        return NY_FALSE;
      },
      rt_contains_tagged_key: (container, key) => {
        const table = globalThis.__nyWebDicts[ny.ptr(container)];
        if (table) return ny.bool(table.has(webDictKey(key)));
        return NY_FALSE;
      },
      rt_dict_clear_raw: (dict) => {
        const table = globalThis.__nyWebDicts[ny.ptr(dict)];
        if (table) table.clear();
        return dict;
      },
      rt_dict_merge_raw: (dict, other) => {
        const target = globalThis.__nyWebDicts[ny.ptr(dict)];
        const source = globalThis.__nyWebDicts[ny.ptr(other)];
        if (target && source) for (const [k, v] of source) target.set(k, v);
        return dict;
      },
      rt_native_dict_set_str_compact: (dict, key, value) => {
        const handle = ny.ptr(dict);
        const table = globalThis.__nyWebDicts[handle];
        if (!table) return dict;
        table.set(webDictKey(key), value);
        return dict;
      },
      rt_native_dict_set_nir_i64: (dict, key, value) => {
        const table = globalThis.__nyWebDicts[ny.ptr(dict)];
        if (!table) return dict;
        table.set(webDictKey(key), value);
        return dict;
      },
      rt_native_dict_set_nir_i64_raw_int: (dict, key, value) => {
        const table = globalThis.__nyWebDicts[ny.ptr(dict)];
        if (!table) return dict;
        table.set(webDictKey(key), ny.tag(ny.int(value)));
        return dict;
      },
      rt_native_dict_set_nir_i64_raw_int_key: (dict, key, value) => {
        const table = globalThis.__nyWebDicts[ny.ptr(dict)];
        if (!table) return dict;
        const k = BigInt.asIntN(64, BigInt(key || 0));
        table.set((k & 1n) === 1n ? k >> 1n : k, ny.tag(ny.int(value)));
        return dict;
      },
      rt_tbuf_register_static_handle: (value) => {
        registerWebTbuf(value);
        return BigInt.asIntN(64, BigInt(value || 0));
      },
      rt_tbuf_clone_raw: (buffer) => {
        registerWebTbuf(buffer);
        const source = globalThis.__nyWebTbufs[ny.ptr(buffer)];
        if (!source) return 0n;
        const stride = source.stride || 8;
        const capacity = Math.max(8, source.capacity || 0, source.count);
        const p = ny.alloc(memoryRef, Math.max(32, capacity * stride + 32)) + 16;
        ny.u8(memoryRef).fill(0, p, p + capacity * stride);
        const entry = {
          ptr: p,
          count: source.count,
          capacity,
          stride,
          memCapacity: capacity,
          values: source.values.slice(),
        };
        globalThis.__nyWebTbufs[p] = entry;
        const copySlots = Math.min(source.memCapacity || 0, capacity);
        if (copySlots > 0) {
          const bytes = ny.u8(memoryRef);
          bytes.set(bytes.slice(source.ptr, source.ptr + copySlots * stride), p);
        }
        return BigInt(p);
      },
      rt_tbuf_new_raw: (count = 0n, elemSize = 8n) => {
        const n = Math.max(0, ny.int(count));
        const stride = Math.max(1, ny.int(elemSize));
        const capacity = Math.max(8, n);
        const p = ny.alloc(memoryRef, Math.max(32, capacity * stride + 32)) + 16;
        ny.u8(memoryRef).fill(0, p, p + capacity * stride);
        globalThis.__nyWebTbufs[p] = { ptr: p, count: n, capacity, stride, memCapacity: capacity, values: Array(n).fill(0n) };
        return BigInt(p);
      },
      rt_list_new_raw: (capacity = 0n) => {
        const cap = Math.max(8, ny.int(capacity));
        const p = ny.alloc(memoryRef, Math.max(32, cap * 8 + 32)) + 16;
        ny.u8(memoryRef).fill(0, p, p + cap * 8);
        globalThis.__nyWebTbufs[p] = { ptr: p, count: 0, capacity: cap, stride: 8, memCapacity: cap, values: [] };
        return BigInt(p);
      },
      rt_list_new_sized_uninit: (n = 0n) => {
        const count = Math.max(0, ny.int(n));
        const cap = Math.max(8, count);
        const p = ny.alloc(memoryRef, Math.max(32, cap * 8 + 32)) + 16;
        ny.u8(memoryRef).fill(0, p, p + cap * 8);
        globalThis.__nyWebTbufs[p] = { ptr: p, count, capacity: cap, stride: 8, memCapacity: cap, values: Array(count).fill(0n) };
        return BigInt(p);
      },
      rt_tbuf_len_raw: (buffer) => BigInt(globalThis.__nyWebTbufs[ny.ptr(buffer)]?.count || 0),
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
        const table = globalThis.__nyWebTbufs[ny.ptr(v)];
        if (table) {
          const at = i < 0 ? table.count + i : i;
          const found = tbufReadValue(table, at);
          return found === null ? fallback : found;
        }
        return ny.listGet(memoryRef, v, ny.tag(i), fallback);
      },
      rt_tbuf_append_tagged: (buffer, value) => {
        const p = ny.ptr(buffer);
        const table = globalThis.__nyWebTbufs[p];
        if (!table) return buffer;
        const at = table.count++;
        tbufWriteValue(p, table, at, value);
        table.capacity = Math.max(table.capacity || 0, table.count);
        return buffer;
      },
      rt_tbuf_append_raw: (buffer, value) => {
        const p = ny.ptr(buffer);
        const table = globalThis.__nyWebTbufs[p];
        if (!table) return buffer;
        const at = table.count++;
        tbufWriteValue(p, table, at, value, true);
        table.capacity = Math.max(table.capacity || 0, table.count);
        return buffer;
      },
      rt_tbuf_append_i64_raw: (buffer, value) => {
        const p = ny.ptr(buffer);
        const table = globalThis.__nyWebTbufs[p];
        if (!table) return buffer;
        const at = table.count++;
        tbufWriteValue(p, table, at, BigInt.asIntN(64, BigInt(value || 0)), true);
        table.capacity = Math.max(table.capacity || 0, table.count);
        return buffer;
      },
      rt_tbuf_set_i64_raw: (buffer, index, value) => {
        const p = ny.ptr(buffer);
        const table = globalThis.__nyWebTbufs[p];
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        if (!table || i < 0 || i >= (table.capacity || table.count)) return buffer;
        tbufWriteValue(p, table, i, BigInt(value || 0), true);
        table.count = Math.max(table.count, i + 1);
        return buffer;
      },
      rt_tbuf_set_tagged: (buffer, index, value) => {
        const p = ny.ptr(buffer);
        const table = globalThis.__nyWebTbufs[p];
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        if (!table || i < 0 || i >= (table.capacity || table.count)) return buffer;
        tbufWriteValue(p, table, i, value);
        table.count = Math.max(table.count, i + 1);
        return buffer;
      },
      rt_tbuf_index_any_raw: (buffer, index) => {
        const table = globalThis.__nyWebTbufs[ny.ptr(buffer)];
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        if (!table || i < 0 || i >= table.count) return 0n;
        const found = tbufReadValue(table, i);
        return found === null ? 0n : found;
      },
      rt_tbuf_get: (buffer, index, fallback = 0n) => {
        const table = globalThis.__nyWebTbufs[ny.ptr(buffer)];
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        if (!table) return fallback;
        const found = tbufReadValue(table, i);
        return found === null ? fallback : found;
      },
      rt_tbuf_get_any: (buffer, index, fallback = 0n) => {
        const table = globalThis.__nyWebTbufs[ny.ptr(buffer)];
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        if (!table) return fallback;
        const found = tbufReadValue(table, i);
        return found === null ? fallback : found;
      },
      rt_tbuf_index_read_raw: (buffer, index, fallback = 0n) => {
        const table = globalThis.__nyWebTbufs[ny.ptr(buffer)];
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        if (!table) return fallback;
        const found = tbufReadValue(table, i);
        return found === null ? fallback : found;
      },
      rt_tbuf_index_any_f64: (buffer, index) => {
        const table = globalThis.__nyWebTbufs[ny.ptr(buffer)];
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        const found = table ? tbufReadValue(table, i) : null;
        return Number(ny.numeric(memoryRef, found === null ? 0n : found));
      },
      rt_tbuf_extend: (buffer, other) => {
        const destination = globalThis.__nyWebTbufs[ny.ptr(buffer)];
        registerWebTbuf(other);
        const source = globalThis.__nyWebTbufs[ny.ptr(other)];
        if (destination && source) {
          for (let i = 0; i < source.count; i++) {
            const value = tbufReadValue(source, i);
            const at = destination.count++;
            tbufWriteValue(ny.ptr(buffer), destination, at, value === null ? 0n : value);
          }
        }
        return buffer;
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
        const logical = virtualPath(runtimeCString(path));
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
        const table = globalThis.__nyWebTbufs[p];
        if (table) {
          const stride = table.stride || 8;
          const capacity = Math.max(8, table.capacity || 0, table.count);
          const outP = ny.alloc(memoryRef, Math.max(32, capacity * stride + 32)) + 16;
          ny.u8(memoryRef).fill(0, outP, outP + capacity * stride);
          const entry = {
            ptr: outP,
            count: table.count,
            capacity,
            stride,
            memCapacity: capacity,
            values: table.values.slice(),
            isTuple: table.isTuple,
          };
          globalThis.__nyWebTbufs[outP] = entry;
          for (let i = 0; i < table.count; i++) {
            const v = tbufReadValue(table, i);
            tbufWriteValue(outP, entry, i, v === null ? 0n : v);
          }
          return BigInt(outP);
        }
        const dict = globalThis.__nyWebDicts[p];
        if (dict) {
          const out = newWebDict();
          const copy = globalThis.__nyWebDicts[ny.ptr(out)];
          for (const [k, v] of dict) copy.set(k, v);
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
        const table = globalThis.__nyWebTbufs[ny.ptr(lst)];
        if (table) table.isTuple = true;
        return lst;
      },
      rt_mark_dynamic_callable_word_args: (fn) => fn,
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
        const table = globalThis.__nyWebTbufs[p];
        if (table) {
          const values = [];
          for (let i = 0; i < table.count; i++) {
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
          for (let i = 0; i < values.length; i++) tbufWriteValue(p, table, i, values[i]);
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
        const n = Math.max(0, ny.int(count));
        const stride = Math.max(1, ny.int(elemSize));
        const capacity = Math.max(8, n);
        const p = ny.alloc(memoryRef, Math.max(32, capacity * stride + 32)) + 16;
        ny.u8(memoryRef).fill(0, p, p + capacity * stride);
        globalThis.__nyWebTbufs[p] = { ptr: p, count: n, capacity, stride, memCapacity: capacity, values: Array(n).fill(0n) };
        return BigInt(p);
      },
      rt_tbuf_pop_any: (buffer) => {
        const p = ny.ptr(buffer);
        const table = globalThis.__nyWebTbufs[p];
        if (!table || table.count <= 0) return 0n;
        const value = tbufReadValue(table, table.count - 1);
        table.count--;
        table.values.length = Math.min(table.values.length, table.count);
        if (table.count < (table.memCapacity || 0)) {
          const stride = table.stride || 8;
          ny.writeI64(memoryRef, p + table.count * stride, 0n);
        }
        return value === null ? 0n : value;
      },
      rt_tbuf_tag: (buffer, index) => {
        const p = ny.ptr(buffer);
        const table = globalThis.__nyWebTbufs[p];
        const i = Number(BigInt.asIntN(64, BigInt(index || 0)));
        if (!table || i < 0 || i >= table.count) return 0n;
        if ((table.stride || 8) >= 24 && i < (table.memCapacity || 0)) {
          const tag = ny.readI64(memoryRef, p + i * table.stride + 16);
          return tag === 0n ? 3n : tag;
        }
        return 3n;
      },
      rt_tbuf_to_cstr: (buffer) => {
        const p = ny.ptr(buffer);
        const table = globalThis.__nyWebTbufs[p];
        if (!table) return ny.string(memoryRef, "");
        const items = [];
        for (let i = 0; i < table.count; i++) {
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
        const dv = new DataView(ny.u8(memoryRef).buffer);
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
          bytes.set(bytes.slice(q, q + n), p);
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
      rt_zalloc_raw: (size) => {
        const n = Math.max(0, Number(BigInt.asIntN(64, BigInt(size || 0))));
        const base = ny.alloc(memoryRef, Math.max(1, n) + 16);
        ny.u8(memoryRef).fill(0, base, base + Math.max(1, n) + 16);
        globalThis.__nyRuntimeAllocSizes ||= new Map();
        globalThis.__nyRuntimeAllocSizes.set(base + 16, n);
        return BigInt(base + 16);
      },
      rt_realloc_raw: (pointer, size) => {
        const n = Number(BigInt.asIntN(64, BigInt(size || 0)));
        const old = ny.ptr(pointer);
        if (n < 0) return 0n;
        const base = ny.alloc(memoryRef, Math.max(1, n) + 16);
        const p = base + 16;
        globalThis.__nyRuntimeAllocSizes ||= new Map();
        const oldSize = old > 0 ? (globalThis.__nyRuntimeAllocSizes.get(old) || 0) : 0;
        if (old > 0 && oldSize > 0) {
          const bytes = ny.u8(memoryRef);
          bytes.set(bytes.slice(old, old + Math.min(oldSize, n)), p);
        }
        globalThis.__nyRuntimeAllocSizes.set(p, n);
        return BigInt(p);
      },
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
      rt_list_set_len_raw: (lst, n) => {
        webListSetLen(lst, n);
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
        let want = BigInt.asIntN(64, BigInt(tag || 0));
        if ((want < 100n || want > 150n) && (want & 1n) === 1n) want >>= 1n;
        if (want === 110n) return ny.bool(ny.isFloat(memoryRef, v));
        if (want === 121n && ny.tagof(memoryRef, v) === 120n) return NY_TRUE;
        const got = ny.tagof(memoryRef, v);
        return ny.bool(got === want);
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
      rt_pop_run_defer: () => 0n,
      rt_set_panic_env: () => 0n,
      rt_clear_panic_env: () => 0n,
      rt_get_panic_val: () => 0n,
      rt_trace_loc: () => 0n,
      rt_flt_box_val: (bits) => ny.fltBox(memoryRef, bits),
      rt_f64_bits: (value) => {
        const buf = new ArrayBuffer(8);
        const view = new DataView(buf);
        view.setFloat64(0, Number(value), true);
        return view.getBigInt64(0, true);
      },
      rt_flt_box_val32: (bits32) => {
        const buf = new ArrayBuffer(4);
        const view = new DataView(buf);
        view.setUint32(0, Number(ny.int(bits32)) >>> 0, true);
        return ny.fltFromNumber(memoryRef, view.getFloat32(0, true));
      },
      rt_flt_unbox_val: (v) => ny.fltBits(memoryRef, v),
      rt_flt_floor: (v) => bigintEncode(BigInt(Math.floor(ny.flt(memoryRef, v)))),
      rt_flt_ceil: (v) => bigintEncode(BigInt(Math.ceil(ny.flt(memoryRef, v)))),
      rt_flt_round: (v) => bigintEncode(BigInt(Math.round(ny.flt(memoryRef, v)))),
      rt_flt_is_nan: (v) => ny.bool(Number.isNaN(ny.flt(memoryRef, v))),
      rt_flt_is_inf: (v) => ny.bool(!Number.isFinite(ny.flt(memoryRef, v))),
      rt_sin_f64: (v) => Math.sin(Number(v)),
      rt_cos_f64: (v) => Math.cos(Number(v)),
      rt_sqrt_f64: (v) => Math.sqrt(Number(v)),
      rt_f64_pow: (a, b) => Math.pow(Number(a), Number(b)),
      rt_fmod_f64: (a, b) => Number(a) % Number(b),
      rt_f64_floor: (v) => Math.floor(Number(v)),
      rt_f64_ceil: (v) => Math.ceil(Number(v)),
      rt_f64_round: (v) => Math.round(Number(v)),
      rt_flt_unbox_val32: (v) => {
        const buf = new ArrayBuffer(4);
        const view = new DataView(buf);
        view.setFloat32(0, ny.flt(memoryRef, v), true);
        return ny.tag(view.getUint32(0, true));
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
      rt_exit: () => { flushStdout(); return 1n; },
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
      "core.os.exit": () => 0n,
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

  function makeImports(meta, module, memoryRef) {
    const asyncifyRef = { controller: null, closed: false };
    const host = { ...makeRuntimeImports(meta, memoryRef, asyncifyRef), ...makeWebImports(meta, memoryRef), ...makeUiImports(memoryRef, asyncifyRef) };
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
        imports[imp.module][imp.name] = host[imp.name] || (() => {
          if (/^(?:FT_|egl[A-Z]|gl[A-Z]|vk[A-Z]|wl_[a-z]|jack_[a-z]|pa_[a-z]|snd_[a-z])/.test(imp.name) ||
              ["_setjmp", "poll", "xkb_state_mod_index_is_active"].includes(imp.name)) {
            throw new Error(`${meta.id}: native renderer import ${imp.module}.${imp.name} is unreachable in the browser`);
          }
          throw new Error(`${meta.id}: unsupported import ${imp.module}.${imp.name}`);
        });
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
      await preloadAssets(meta);
      if (token !== runtimeToken || currentMeta !== meta) return;
      const bytes = meta.wasmBytes || (meta.wasmBase64 ? (() => {
        const raw = atob(meta.wasmBase64);
        const b = new Uint8Array(raw.length);
        for (let i = 0; i < raw.length; i++) b[i] = raw.charCodeAt(i);
        return b;
      })() : await (await fetch(meta.wasm)).arrayBuffer());

      const module = await WebAssembly.compile(bytes);
      const memoryRef = { memory: fallbackMemory, heapTop: 1048576, managedObjects: new Set() };
      const importState = makeImports(meta, module, memoryRef);
      const instance = await WebAssembly.instantiate(module, importState.imports);
      if (token !== runtimeToken || currentMeta !== meta) return;
      memoryRef.memory = instance.exports.memory || memoryRef.memory;
      const entry = selectedEntry(instance.exports);
      const browserEntry = Boolean(meta.asyncify) || ["ny_web_frame", "ny_web_render", "ny_web_main"].some(n => typeof instance.exports[n] === "function");
      const oneShot = !browserEntry;
      currentRuntime = { id: meta.id, exports: instance.exports, memory: memoryRef.memory, entry, ran: false, oneShot, asyncify: null };
      if (meta.asyncify) {
        if (!entry || typeof instance.exports.asyncify_get_state !== "function") throw new Error(`${meta.id}: asyncify metadata does not match this Wasm module`);
        currentRuntime.asyncify = makeAsyncify(instance, memoryRef, () => instance.exports[entry]());
        importState.asyncifyRef.controller = currentRuntime.asyncify;
      }
      setStageMode(oneShot ? "cli" : "web");
      fitCanvas();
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
          const delay = currentRuntime.asyncify.resumeDelay();
          const resume = (ts) => {
            if (!currentRuntime || !currentRuntime.asyncify) return;
            const nextDt = lastTime ? Math.min(0.05, (ts - lastTime) / 1000) : baseDt;
            lastTime = ts;
            currentRuntime.asyncify.resume(nextDt);
            if (currentRuntime.asyncify.needsResume()) {
              currentRuntime.asyncify.finishUnwind();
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
      console.error(err && err.stack ? err.stack : err);
      resetBrowserBoundary();
      currentRuntime = null;
      setKernelStatus("Error", "warn");
      resetOutput([currentMeta.id, "runtime error", err.message || err.stack]);
      if (wantsCliStage(currentMeta, currentRuntime)) refreshCliStage();
      else drawStatusSurface("Runtime Error", [err.message]);
    }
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
    const dt = lastTime ? Math.min(0.05, (ts - lastTime) / 1000) : 0.016;
    lastTime = ts;
    if (running && (!currentRuntime || (!currentRuntime.oneShot && !currentRuntime.asyncify))) runFrame(dt);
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
  window.addEventListener("keydown", (e) => {
    const code = e.keyCode || e.which || 0;
    input.key = e.key;
    if (!input.codes.has(code)) input.pressed.add(code);
    input.codes.add(code);
    resumeAudio();
  });
  window.addEventListener("keyup", (e) => { input.codes.delete(e.keyCode || e.which || 0); });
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
