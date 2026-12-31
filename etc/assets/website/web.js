let current = null;
const $ = (id) => document.getElementById(id);
const esc = (s) =>
  String(s ?? "").replace(
    /[&<>"']/g,
    (m) =>
      ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[
        m
      ],
  );
const jsArg = (s) =>
  String(s ?? "")
    .replace(/\\/g, "\\\\")
    .replace(/'/g, "\\'");
const routeHash = (name, symbol = null) => {
  const base = encodeURIComponent(String(name ?? "").trim());
  const sym = symbol == null ? "" : String(symbol).trim();
  return "#" + base + (sym ? "::" + encodeURIComponent(sym) : "");
};
function manualRootUrl() {
  const url = new URL(window.location.href);
  url.hash = "";
  url.search = "";
  if (/\/index\.html?$/i.test(url.pathname))
    url.pathname = url.pathname.replace(/\/index\.html?$/i, "/");
  return url.href;
}
function feedUrl() {
  try {
    return new URL("feed.xml", manualRootUrl()).href;
  } catch {
    return "feed.xml";
  }
}
function sameUrl(a, b) {
  try {
    return (
      new URL(a, window.location.href).href ===
      new URL(b, window.location.href).href
    );
  } catch {
    return String(a || "") === String(b || "");
  }
}
function writeRoute(url, options = {}) {
  if (options.preserveHash) return;
  const target = new URL(url, window.location.href).href;
  if (sameUrl(target, window.location.href)) return;
  const mode = options.replaceRoute ? "replaceState" : "pushState";
  try {
    history[mode](null, "", target);
  } catch {
    window.location.href = target;
  }
}
function goHome(event = null) {
  if (event) event.preventDefault();
  selectModule("Overview", null, { preserveHash: true });
  writeRoute(manualRootUrl());
}
const decodeRouteHash = (s) => {
  try {
    return decodeURIComponent(s);
  } catch {
    return s;
  }
};
const slugifyHeading = (s) =>
  String(s ?? "")
    .toLowerCase()
    .replace(/`/g, "")
    .replace(/[^a-z0-9_.-]+/g, "-")
    .replace(/^-+|-+$/g, "") || "section";
const cleanHTML = (html) =>
  DOMPurify.sanitize(String(html ?? ""), {
    USE_PROFILES: { html: true, svg: true },
    ADD_TAGS: ["svg", "path", "circle", "ellipse", "rect", "line", "polyline"],
    ADD_ATTR: [
      "aria-expanded",
      "aria-hidden",
      "aria-label",
      "aria-pressed",
      "class",
      "cx",
      "cy",
      "d",
      "data-code-action",
      "data-code-label",
      "data-code-toggle",
      "data-copy",
      "data-copy-source",
      "data-feed-copy",
      "data-doc-anchor",
      "data-doc-route",
      "data-internal-module",
      "data-internal-toggle",
      "data-module-source",
      "data-route-copy",
      "data-select-module",
      "data-select-symbol",
      "data-select-tag",
      "data-source-module",
      "fill",
      "height",
      "href",
      "r",
      "rel",
      "role",
      "src",
      "rx",
      "stroke",
      "stroke-linecap",
      "stroke-linejoin",
      "stroke-width",
      "target",
      "title",
      "type",
      "viewBox",
      "width",
      "x",
      "x1",
      "x2",
      "y",
      "y1",
      "y2",
    ],
  });
const setHTML = (id, html) => {
  const el = $(id);
  if (el) el.innerHTML = cleanHTML(html);
};
const setPageTitle = (title) => {
  const page = String(title || "Manual").trim() || "Manual";
  document.title = `Nytrix - ${page}`;
};
let apiModuleList = [];
let overviewModule = null;
let navTreeCache = {};
let markdownDocsCache = [];
let docTreeCache = null;
let searchTimer = null;
let navHideTimer = null;
let categoryModulesByPath = new Map();
const INTERNAL_SYMBOLS_STORAGE_KEY = "nytrix.docs.showInternals";
let showInternalSymbols = (() => {
  try {
    return localStorage.getItem(INTERNAL_SYMBOLS_STORAGE_KEY) === "1";
  } catch {
    return false;
  }
})();
const apiModules = () => apiModuleList;
const countApiModules = () => apiModules().length;
const countAllSyms = () =>
  apiModules().reduce((n, m) => n + (m.symbols ? m.symbols.length : 0), 0);
const moduleByName = new Map();
const markdownDocByName = new Map();
const categorySet = new Set();
const tagIndex = new Map();
let tagEntries = [];
let searchRows = [];
const moduleExists = (name) => moduleByName.has(name);
const docTitle = (doc) => esc((doc && (doc.title || doc.name)) || "");
const titleCaseSegment = (segment) =>
  String(segment ?? "")
    .replace(/[-_]+/g, " ")
    .replace(/\b\w/g, (ch) => ch.toUpperCase());
const docSegmentNavTitle = (segment) =>
  esc(titleCaseSegment(segment).toUpperCase());
const docLeafTitle = (doc) => {
  const title = String((doc && (doc.title || doc.name)) || "");
  return esc(title.split(" / ").pop().split("/").pop());
};
const MARKDOWN_DOC_PRIORITY = [
  "README",
  "learn/start",
  "learn/status",
  "learn/programs",
  "learn/repl",
  "learn/ui",
  "learn/tooling",
  "learn/networking",
  "learn/packages",
  "learn/performance",
  "learn/comptime",
  "learn/proofs",
  "learn/effect",
  "learn/native",
  "learn/debugging",
  "spec/index",
  "spec/units",
  "spec/pipeline",
  "spec/values",
  "spec/memory",
  "spec/functions",
  "spec/types",
  "spec/operators",
  "spec/patterns",
  "spec/control-flow",
  "spec/errors",
  "spec/comptime",
  "spec/native",
  "spec/runtime",
  "spec/syntax",
  "CHANGELOG",
  "CONTRIBUTE",
  "NY",
  "NYTRIX",
];
// The home page is a curated entry point. Every documentation page remains
// available in the manual tree and search, but only these routes become cards.
const OVERVIEW_DOC_ROUTES = {
  learn: new Set([
    "learn/start",
    "learn/programs",
    "learn/status",
    "learn/debugging",
    "learn/ui",
    "learn/native",
  ]),
  spec: new Set([
    "spec/syntax",
    "spec/types",
    "spec/values",
    "spec/functions",
    "spec/memory",
    "spec/errors",
  ]),
};
const DOC_CARD_SUMMARIES = new Map(
  Object.entries({
    README: "Docs map and command index.",
    CHANGELOG: "Release notes and maintenance checks.",
    CONTRIBUTE: "Contributor workflow and technical reference.",
    "learn/start": "Build, run, and check one file.",
    "learn/status": "Experimental status, execution routes, and feature limits.",
    "learn/programs": "Scripts, modules, imports, entrypoints.",
    "learn/repl": "Interactive probes and completions.",
    "learn/ui": "Windows, input, rendering, text, assets.",
    "learn/tooling": "Format, test, docs, packages, builds.",
    "learn/networking": "HTTP, sockets, servers, TLS, processes.",
    "learn/packages": "Manifests, dependencies, installs, lockfiles.",
    "learn/performance": "Compile-time and runtime measurement.",
    "learn/comptime": "Comptime tables, templates, and generated code.",
    "learn/proofs": "Compile-time facts and proof witnesses.",
    "learn/effect": "Effect contracts and checked boundaries.",
    "learn/native": "C ABI, layouts, pointers, handles.",
    "learn/debugging": "Write tests, trace failures and check ownership.",
    "spec/index": "Language and compiler reference index.",
    "spec/units": "Source units, imports, modules, and execution.",
    "spec/pipeline": "How source becomes a checked program and running artifact.",
    "spec/values": "Literals, strings, containers, equality.",
    "spec/memory": "Value representation, allocation prefixes, and ABI conversion.",
    "spec/functions": "Parameters, returns, lambdas, attributes.",
    "spec/types": "Typed values, generics, ADTs, strict checks.",
    "spec/operators": "Arithmetic, calls, indexing, member access.",
    "spec/patterns": "Case and match dispatch forms.",
    "spec/control-flow": "Branches, loops, cleanup, error flow.",
    "spec/errors": "Assertions, panics, results, diagnostics.",
    "spec/comptime": "Compile-time code and generated declarations.",
    "spec/native": "Layouts, externs, pointers, ABI rules.",
    "spec/runtime": "Execution modes, memory, ownership, async.",
    "spec/syntax": "Source spellings and grammar forms.",
  }),
);
const MARKDOWN_DOC_LABELS = new Map([
  ["CONTRIBUTE", "Contributing"],
  ["CHANGELOG", "Changelog"],
  ["learn/comptime", "Comptime"],
  ["spec/units", "Units"],
  ["spec/pipeline", "Pipeline"],
  ["spec/memory", "Memory"],
  ["spec/control-flow", "ControlFlow"],
]);
const API_NAMESPACE_SUMMARIES = new Map(
  Object.entries({
    "core":
      "Core values, collections, strings, assertions, reflection, terminal helpers, queues, and channels.",
    "core.math":
      "Numbers, vectors, matrices, finite fields, number theory, and analysis helpers.",
    "core.math.analysis":
      "Dictionary, n-gram, word-frequency, and side-channel analysis helpers.",
    "core.math.algebra":
      "Polynomials, finite fields, Hensel lifting, rationals, and quaternions.",
    "core.math.cipher":
      "Classical, symmetric, and block ciphers with modes, streams, and attacks.",
    "core.math.coding":
      "Error-correcting codes such as Reed-Solomon.",
    "core.math.encoding":
      "Base, hex, and byte-level encodings.",
    "core.math.hash":
      "Hashes, HMAC, checksums, and digest helpers.",
    "core.math.password":
      "Password hashing and crypt(3) schemes: bcrypt, scrypt, yescrypt, SunMD5, and variants.",
    "core.math.prng":
      "Pseudo-random generators and state recovery.",
    "core.math.public_key":
      "RSA, elliptic-curve, discrete-log, and homomorphic public-key helpers.",
    "core.math.transform":
      "FFT, DCT, MDCT, and number-theoretic transforms.",
    "core.math.factorization":
      "Fermat, Pollard, ECM, primality, and known-prime helpers.",
    "core.math.lattice":
      "LLL, CVP, BKZ, basis matrices, and reduction reports.",
    "core.os":
      "Files, paths, processes, environment, time, threads, async work, networking, UI, and native boundaries.",
    "core.os.net":
      "HTTP clients, HTTP servers, sockets, TLS transport, tubes, transcripts, and remote process helpers.",
    "core.os.sound":
      "Audio devices, formats, playback helpers, and sound-facing native integration.",
    "core.os.render.viewer.ui":
      "Windows, input, rendering, terminal UI, scenes, and platform backends.",
    "core.math.parse":
      "Structured data, source syntax, images, fonts, compressed data, and 3D asset parsing.",
    "core.math.parse.data":
      "JSON, YAML, TOML, CSV, XML, SQL, zlib, and related data-format helpers.",
    "core.math.parse.img":
      "Image codecs, metadata, loading, saving, and pixel format utilities.",
    "core.math.parse.syntax":
      "Tokenizers and highlighters for Nytrix and common source formats.",
    "core.math.parse.3d":
      "3D asset loading, glTF scene inspection, meshes, materials, and asset workflow helpers.",
  }),
);
const SEARCH_LIMIT = 120;
const sortMarkdownDocs = (docs) =>
  docs.slice().sort((docA, docB) => {
    const metaA = markdownDocMeta(docA);
    const metaB = markdownDocMeta(docB);
    if (metaA.order !== metaB.order) return metaA.order - metaB.order;
    const a = docA.name,
      b = docB.name,
      ia = MARKDOWN_DOC_PRIORITY.indexOf(a),
      ib = MARKDOWN_DOC_PRIORITY.indexOf(b);
    if (ia !== -1 && ib !== -1) return ia - ib;
    if (ia !== -1) return -1;
    if (ib !== -1) return 1;
    return a.localeCompare(b);
  });
const markdownDocMeta = (doc) => {
  if (!doc)
    return { audience: "user", featured: false, order: 1000, overview: true };
  if (doc._nytrixMeta) return doc._nytrixMeta;
  const raw = String(doc.html || "");
  const match = raw.match(/<!--\s*nytrix-doc:\s*(\{[\s\S]*?\})\s*-->/i);
  let meta = {};
  if (match) {
    try {
      const parsed = JSON.parse(match[1]);
      if (parsed && typeof parsed === "object") meta = parsed;
    } catch (_) {
      meta = {};
    }
  }
  const route = String(doc.name || "");
  doc._nytrixMeta = {
    audience: typeof meta.audience === "string" ? meta.audience : "user",
    featured: meta.featured === true,
    group:
      typeof meta.group === "string"
        ? meta.group
        : route.split("/")[0] || "manual",
    order: Number.isFinite(Number(meta.order)) ? Number(meta.order) : 1000,
    overview: meta.overview !== false,
    summary: typeof meta.summary === "string" ? meta.summary.trim() : "",
  };
  return doc._nytrixMeta;
};
const stripDocText = (text) =>
  String(text ?? "")
    .replace(/```[\s\S]*?```/g, " ")
    .replace(/`([^`]+)`/g, "$1")
    .replace(/!\[[^\]]*]\([^)]*\)/g, " ")
    .replace(/\[[^\]]*]\([^)]*\)/g, (match) =>
      match.replace(/^\[|\]\([^)]*\)$/g, ""),
    )
    .replace(/^\s*[-*+]\s+\[[ xX]\]\s+/gm, "")
    .replace(/^\s*(?:[-*+]|\d+[.)])\s+/gm, "")
    .replace(/[#>*_~|]/g, " ")
    .replace(/\s+/g, " ")
    .trim();
const markdownDocSummary = (doc) => {
  const meta = markdownDocMeta(doc);
  if (meta.summary) return meta.summary;
  const raw = String((doc && doc.html) || "")
    .replace(/\r\n?/g, "\n")
    .replace(/```[\s\S]*?```/g, "\n");
  const paragraphs = [];
  const listFallbacks = [];
  let current = [];
  let skipListContinuation = false;
  const flush = () => {
    if (!current.length) return;
    paragraphs.push(current.join(" "));
    current = [];
  };
  raw.split("\n").forEach((line) => {
    const trimmed = line.trim();
    const isNoise =
      !trimmed ||
      /^#{1,6}\s+/.test(trimmed) ||
      /^[-*_]{3,}$/.test(trimmed) ||
      /^\|/.test(trimmed) ||
      /^[-:| ]+$/.test(trimmed);
    if (isNoise) {
      flush();
      skipListContinuation = false;
      return;
    }
    if (skipListContinuation && /^\s{2,}\S/.test(line)) return;
    skipListContinuation = false;
    if (/^[-*+]\s+\[[ xX]\]\s+/.test(trimmed)) {
      flush();
      skipListContinuation = true;
      return;
    }
    const list = trimmed.match(/^(?:[-*+]|\d+[.)])\s+(.+)$/);
    if (list) {
      flush();
      const cleanList = stripDocText(list[1]);
      if (cleanList && !/^todo\b/i.test(cleanList))
        listFallbacks.push(cleanList);
      skipListContinuation = true;
      return;
    }
    current.push(trimmed);
  });
  flush();
  const text =
    paragraphs
      .map(stripDocText)
      .find((s) => /[A-Za-z]/.test(s) && s.length >= 24) ||
    listFallbacks.find((s) => /[A-Za-z]/.test(s) && s.length >= 24) ||
    stripDocText(paragraphs[0] || listFallbacks[0] || "");
  if (!text) return `${markdownDocLabel(doc)} manual page.`;
  return clipSummary(text, 170);
};
const markdownDocCardSummary = (doc) => {
  const route = String((doc && doc.name) || "");
  const fixed = DOC_CARD_SUMMARIES.get(route);
  if (fixed) return fixed;
  let text = markdownDocSummary(doc);
  const sentence = text.match(/^(.{24,92}?[.!?])(?:\s|$)/);
  if (sentence) text = sentence[1];
  return clipSummary(text, 96);
};
// Shorten a summary without cutting through TeX: a clip inside `$..$` or
// `\\(..\\)` leaves an unbalanced delimiter MathJax then mis-renders.
function clipSummary(text, max) {
  if (text.length <= max) return text;
  let cut = text.slice(0, max - 3);
  const opens = (cut.match(/\\\(/g) || []).length;
  const closes = (cut.match(/\\\)/g) || []).length;
  if (opens > closes) cut = cut.slice(0, cut.lastIndexOf("\\("));
  if ((cut.replace(/\\\$/g, "").match(/\$/g) || []).length % 2)
    cut = cut.slice(0, cut.lastIndexOf("$"));
  return `${cut.trim()}...`;
}

const markdownDocLabel = (doc) => {
  const route = String((doc && doc.name) || "");
  return (
    MARKDOWN_DOC_LABELS.get(route) ||
    String((doc && (doc.title || doc.name)) || "").split(" / ").pop()
  );
};

const ICON_MASKS =
  typeof location !== "undefined" && location.protocol !== "file:" &&
  typeof CSS !== "undefined" && CSS.supports &&
  (CSS.supports("mask-image", "url(x.svg)") ||
   CSS.supports("-webkit-mask-image", "url(x.svg)"));

function icon(name, cls = "ico") {
  const safe =
    String(name || "box")
      .replace(/[^a-z0-9_-]/gi, "")
      .toLowerCase() || "box";
  const src = `assets/website/svg/${safe}.svg`;
  // Masked spans take the palette's currentColor (the --ico-* tokens); the
  // SVG files keep one neutral fill. Browsers refuse CSS masks over file://,
  // so a page opened from disk keeps the plain image.
  if (ICON_MASKS)
    return `<span class="${cls} ico-${safe} ico-mask" style="--ico-src:url('${src}')" aria-hidden="true"></span>`;
  return `<img class="${cls} ico-${safe}" src="${src}" alt="" aria-hidden="true">`;
}

const collapseIcon = () =>
  `<span class="collapse-icon">${icon("chevron", "ico ico-xs")}</span>`;

// One distinct icon per manual page; Learn and Specification share an icon
// only where both pages describe the same subsystem.
const DOC_ICONS = {
  readme: "book", overview: "book", index: "book", cookbook: "book", ny: "book",
  contribute: "git_branch", changelog: "history",
  architecture: "tree", browser: "globe", build: "wrench",
  comptime: "comptime", concurrency: "timer", currying: "functional",
  debugging: "debug", effect: "effect", examples: "script",
  library: "library", stats: "history", native: "cpu",
  networking: "network", numbers: "math", ownership: "lock",
  packages: "package", performance: "gauge", porting: "porting",
  programs: "mod", rendering: "rendering",
  proofs: "proof", quirks: "list", repl: "repl", safety: "shield",
  start: "play", status: "info", testing: "test", tooling: "gear",
  tour: "route", troubleshooting: "alert", ui: "window",
  verification: "prover", "control-flow": "workflow", dependent: "dependent",
  errors: "error", functions: "callable", ir: "compiler", kernel: "kernel",
  linker: "link", memory: "mem", nyc: "nyc", nyc: "nyc", nyr: "cpu", nytrix: "nytrix",
  operators: "hash", patterns: "regex", pipeline: "tree", runtime: "runtime",
  syntax: "code", traits: "reflect", types: "primitives", units: "collections",
  values: "database",
};

function docIconName(route) {
  const name = String(route || "").toLowerCase();
  const topic = name.slice(name.lastIndexOf("/") + 1);
  return DOC_ICONS[topic] || "text_file";
}

// Core modules with a dedicated icon (etc/assets/images/icons/<name>.svg).
const MODULE_ICONS = new Set([
  "alloc", "cache", "collections", "common", "compiler", "comptime", "config",
  "counter", "cps", "debug", "dependent", "dict", "effect", "error", "format",
  "functional", "general", "indexed", "io", "iter", "kernel", "math", "mem",
  "mod", "nytrix", "os", "primitives", "progress", "proof",
  "prover", "reflect", "regex", "runtime", "set", "str", "tactic",
  "tbuf", "test", "tuple", "unicode", "glob", "parser", "report",
  "term", "checksum", "encoding", "search", "verify", "ast", "film", "physics", "fuzz",
]);

// Use complete namespace segments so similarly named modules do not collide.
const TOOL_ICONS = {
  bench: "gauge", cli: "terminal", doc: "book", film: "film", fingerprints: "checksum",
  fixtures: "test", fmt: "code_edit", gate: "verify", mesh: "meshlets", metrics: "meter",
  project: "package", records: "database", reports: "report", shapes: "asset_model", worker: "gear",
};
const VIEWER_ICONS = {
  apps: "layout_grid", base: "layers", engine: "gear", film: "film",
  graphics: "rendering", interface: "layout_columns", play: "play", ui: "window",
};

function moduleIconName(route) {
  const r = String(route || "");
  if (r === "Home") return "home";
  if (r === "Tags" || r === "tag") return "tag";
  if (r === "core") return "folder";
  const segs = r.split(".");
  // A module's own icon first (core.str, core.math, core.os.io), then the
  // subsystem heuristics below for deeper families without one.
  if (segs[0] === "core") {
    const leaf = segs[segs.length - 1];
    // `core.query` and `core.inspect` use the search glyph; the pack keeps no
    // separate icon for either.
    if (leaf === "query" || leaf === "inspect") return "search";
    if (leaf === "native") return "cpu";
    if (leaf === "atomic") return "atom";
    if (leaf === "editor") return "code_edit";
    if (MODULE_ICONS.has(leaf)) return leaf;
  }
  if (segs[1] === "comp") {
    if (segs[2] === "tools") return TOOL_ICONS[segs[3]] || "wrench";
    return segs[2] === "fuzz" ? "fuzz" : "compiler";
  }
  if (segs[1] === "verify") return "verify";
  if (segs[1] === "math" && segs[2] === "physics") return "physics";
  if (segs[1] === "math" && segs[2] === "nav") return "route";
  if (segs[2] === "render") {
    if (segs[3] === "viewer") return VIEWER_ICONS[segs[4]] || "rendering";
    return segs[3] === "backend" ? "zap" : "rendering";
  }
  if (r.includes(".net.server") || r.includes(".http")) return "server";
  if (
    r.includes(".net.socket") ||
    r.includes(".net.remote") ||
    r.includes(".net.ssh")
  )
    return "network";
  if (r.includes(".net.fetch") || r.includes(".net.requests")) return "globe";
  if (r.includes(".net") || r === "core.os.net") return "cloud";
  if (r.includes(".sound")) return "sound";
  if (r.includes(".ui") || r.includes(".window") || r.includes(".render"))
    return "window";
  if (r.includes(".gpu") || r.includes(".vulkan") || r.includes(".opencl"))
    return "zap";
  if (r.includes(".parse.3d") || r.includes(".gltf") || r.includes(".obj"))
    return "file_3d";
  if (r.includes(".parse.img") || r.includes(".image") || r.includes(".font"))
    return "image";
  if (r.includes(".parse.syntax")) return "code";
  if (r.includes(".parse.data.sql")) return "database";
  if (r.includes(".parse.data") || r.includes(".data")) return "database";
  if (r.includes(".math.hash") || r.includes(".math.password")) return "hash";
  if (
    r.includes(".public_key") ||
    r.includes(".math.analysis") ||
    r.includes(".math.lattice")
  )
    return "key";
  if (r.includes(".math.cipher")) return "lock";
  if (r.includes(".math.prng") || r.includes(".random")) return "dice";
  if (r.includes(".math.encoding") || r.includes(".math.protocol")) return "shield";
  if (r.includes(".thread") || r.includes(".async") || r.includes(".time"))
    return "timer";
  if (r.includes(".ffi") || r.includes(".disasm")) return "cpu";
  if (r.includes(".common") || r === "core.common") return "common";
  if (r.includes(".config") || r === "core.config") return "config";
  if (r.includes(".counter") || r === "core.counter") return "counter";
  if (r.includes(".cps") || r === "core.cps") return "cps";
  if (r.includes(".error") || r === "core.error") return "error";
  if (r.includes(".format") || r === "core.format") return "format";
  if (r.includes(".functional") || r === "core.functional") return "functional";
  if (r.includes(".general") || r === "core.general") return "general";
  if (r.includes(".indexed") || r === "core.indexed") return "indexed";
  if (r.includes(".iter") || r === "core.iter") return "iter";
  if (r.includes(".mod") || r === "core.mod") return "mod";
  if (r.includes(".process") || r.includes(".io") || r.includes(".term"))
    return "terminal";
  if (r.includes(".os") || r === "core.os") return "terminal";
  if (r.includes(".lattice") || r.includes(".factor") || r.includes(".math"))
    return "math";
  if (r.includes(".parse")) return "file";
  if (r.includes(".pkg") || r.includes("package")) return "package";
  if (r.includes(".reflect") || r.includes(".inspect") || r.includes(".debug"))
    return "search";
  if (r.includes(".syntax")) return "code";
  if (r.includes(".tbuf") || r.includes(".buffer")) return "layers";
  if (r.includes(".test") || r.includes(".assert")) return "check";
  if (r.includes(".alloc") || r.includes(".cache")) return "cpu";
  if (segs[0] === "core" && segs.length > 2 && MODULE_ICONS.has(segs[1]))
    return segs[1];
  return "box";
}

function importHref(imp) {
  if (!imp) return routeHash("Overview");
  if (imp.symbol_target === "*" || moduleExists(imp.full_path))
    return routeHash(imp.full_path || imp.module_target);
  if (moduleExists(imp.module_target))
    return routeHash(imp.module_target, imp.symbol_target);
  return routeHash(imp.full_path || imp.module_target || "Overview");
}

function renderImports(imports) {
  if (!imports || !imports.length) return "";
  const groups = {};
  imports.forEach((imp) => {
    const mod = imp.module_target || "global";
    (groups[mod] || (groups[mod] = [])).push(imp);
  });
  let html = `<div class="imports"><div class="codehd"><span>IMPORTS</span></div><ul>`;
  Object.keys(groups)
    .sort()
    .forEach((mod) => {
      const symbolLinks = groups[mod]
        .sort((a, b) => a.symbol_target.localeCompare(b.symbol_target))
        .map((imp) => {
          const display = imp.alias
            ? `${imp.symbol_target} as ${imp.alias}`
            : imp.symbol_target;
          return `<a class="syn-call" href="${importHref(imp)}">${esc(display)}</a>`;
        })
        .join(", ");
      html +=
        mod === "global"
          ? `<li>${symbolLinks}</li>`
          : `<li><a class="syn-module" href="${routeHash(mod)}">${esc(mod)}</a>: ${symbolLinks}</li>`;
    });
  return html + `</ul></div>`;
}

const NY_KEYWORDS = new Set(
  "def mut del fn use as if elif else while for in match case return break continue assert print struct layout module import comptime template emit table with defer try catch true false nil not and or enum type impl operator extern static resource self is from generated export internal asm lambda throw finally".split(
    " ",
  ),
);
const NY_TYPES = new Set(
  "any bool int i8 i16 i32 i64 u8 u16 u32 u64 char float f16 f32 f64 f128 number str dict list set tuple bytes range seq ptr handle fnptr void Result Option Error byte size_t usize isize".split(
    " ",
  ),
);
const NY_LITERALS = new Set("nil true false".split(" "));
const NY_BUILTINS = new Set(
  "len print println assert assert_eq panic warn error get put append pop push slice contains keys values items type typeof repr to_str str_contains is_ptr is_dict is_list is_set is_tuple is_bool is_int is_float is_str int float bool str malloc realloc free zalloc load8 load16 load32 load64 store8 store16 store32 store64 load64_h call0 call1 call2 call3 call4 call5 env pid ticks msleep usleep".split(
    " ",
  ),
);
const NY_OPERATORS = new Set([
  "==",
  "!=",
  "<=",
  ">=",
  "&&",
  "||",
  "??",
  "?.",
  "|>",
  "->",
  "=>",
  "<<",
  ">>",
  "+=",
  "-=",
  "*=",
  "/=",
  "%=",
  "&=",
  "|=",
  "^=",
  "++",
  "--",
  "::",
  "...",
]);

function span(cls, text) {
  return `<span class="${cls}">${esc(text)}</span>`;
}

function classifyIdent(word, nextNonWs, prevNonWs) {
  if (NY_LITERALS.has(word)) return "syn-const";
  if (NY_KEYWORDS.has(word)) return "syn-kw";
  if (nextNonWs === ":") return "syn-type";
  if (/^[A-Z][A-Z0-9_]*$/.test(word)) return "syn-const";
  if (NY_TYPES.has(word) || /^[A-Z][A-Za-z0-9_]*$/.test(word))
    return "syn-type";
  if (word.startsWith("_") && word.toUpperCase() === word) return "syn-const";
  if (nextNonWs === "(")
    return NY_BUILTINS.has(word) ? "syn-builtin" : "syn-call";
  if (prevNonWs === "." || word.includes(".")) return "syn-module";
  if (NY_BUILTINS.has(word)) return "syn-builtin";
  return "syn-ident";
}

function highlight(code) {
  if (!code) return "";
  let out = "";
  let i = 0;
  const n = code.length;
  let expectFnName = false;
  let expectFnLparen = false;
  let fnSigDepth = 0;
  let fnSigDefault = false;
  let expectReturnType = false;
  const nextNonWs = (p) => {
    while (p < n && /\s/.test(code[p])) p++;
    return code[p] || "";
  };
  const prevNonWs = (p) => {
    p--;
    while (p >= 0 && /\s/.test(code[p])) p--;
    return p >= 0 ? code[p] : "";
  };
  const skipTypeSuffix = (p) => {
    let j = p;
    while (/\s/.test(code[j] || "")) j++;
    while (code[j] === "<") {
      let depth = 0;
      while (j < n) {
        if (code[j] === "<") depth++;
        else if (code[j] === ">") {
          depth--;
          j++;
          if (depth <= 0) break;
          continue;
        }
        j++;
      }
      while (/\s/.test(code[j] || "")) j++;
    }
    return j;
  };
  const hasParamNameAfterType = (p) =>
    /[A-Za-z_]/.test(code[skipTypeSuffix(p)] || "");
  const sigWordIsType = (start, end, word) =>
    NY_TYPES.has(word) || hasParamNameAfterType(end) || prevNonWs(start) === "<";

  while (i < n) {
    const c = code[i];
    if (c === ";" || (c === "/" && code[i + 1] === "/")) {
      const start = i;
      while (i < n && code[i] !== "\n") i++;
      out += span("syn-com", code.slice(start, i));
      continue;
    }
    if (
      (c === "f" || c === "F") &&
      (code[i + 1] === '"' || code[i + 1] === "'")
    ) {
      const start = i++;
      const q = code[i++];
      while (i < n) {
        if (code[i] === "\\") {
          i += 2;
          continue;
        }
        if (code[i++] === q) break;
      }
      out += span("syn-str", code.slice(start, i));
      continue;
    }
    if (c === '"' || c === "'") {
      const q = c,
        start = i++;
      const triple = code[i] === q && code[i + 1] === q;
      if (triple) i += 2;
      while (i < n) {
        if (code[i] === "\\") {
          i += 2;
          continue;
        }
        if (triple && code[i] === q && code[i + 1] === q && code[i + 2] === q) {
          i += 3;
          break;
        }
        if (!triple && code[i++] === q) break;
        if (triple) i++;
      }
      out += span("syn-str", code.slice(start, i));
      continue;
    }
    if (c === "@" && /[A-Za-z_]/.test(code[i + 1] || "")) {
      const start = i++;
      while (i < n && /[A-Za-z0-9_]/.test(code[i])) i++;
      out += span("syn-attr", code.slice(start, i));
      continue;
    }
    if (/[0-9]/.test(c) || (c === "." && /[0-9]/.test(code[i + 1] || ""))) {
      const start = i;
      if (code[i] === "0" && /[xX]/.test(code[i + 1] || ""))
        ((i += 2),
          (() => {
            while (i < n && /[0-9A-Fa-f_]/.test(code[i])) i++;
          })());
      else if (code[i] === "0" && /[bB]/.test(code[i + 1] || ""))
        ((i += 2),
          (() => {
            while (i < n && /[01_]/.test(code[i])) i++;
          })());
      else if (code[i] === "0" && /[oO]/.test(code[i + 1] || ""))
        ((i += 2),
          (() => {
            while (i < n && /[0-7_]/.test(code[i])) i++;
          })());
      else {
        while (i < n && /[0-9_]/.test(code[i])) i++;
        if (code[i] === ".") {
          i++;
          while (i < n && /[0-9_]/.test(code[i])) i++;
        }
        if (/[eE]/.test(code[i] || "")) {
          i++;
          if (/[+-]/.test(code[i] || "")) i++;
          while (i < n && /[0-9_]/.test(code[i])) i++;
        }
      }
      while (i < n && /[A-Za-z0-9_]/.test(code[i])) i++;
      out += span("syn-num", code.slice(start, i));
      continue;
    }
    if (/[A-Za-z_]/.test(c)) {
      const start = i++;
      while (i < n && /[A-Za-z0-9_.]/.test(code[i])) i++;
      const word = code.slice(start, i);
      let cls;
      const next = nextNonWs(i);
      if (expectFnName) {
        cls = "syn-call";
        expectFnName = false;
        expectFnLparen = next === "(";
      } else if (expectReturnType && (word === "case" || word === "as")) {
        cls = "syn-kw";
        expectReturnType = false;
      } else if (expectReturnType && !NY_KEYWORDS.has(word)) {
        cls = "syn-type";
      } else if (fnSigDepth > 0 && !fnSigDefault && !NY_KEYWORDS.has(word)) {
        cls = sigWordIsType(start, i, word) ? "syn-type" : "syn-ident";
      } else {
        cls = classifyIdent(word, next, prevNonWs(start));
        if (word === "fn") {
          expectFnName = true;
          expectFnLparen = false;
          expectReturnType = false;
        }
      }
      out += span(cls, word);
      continue;
    }
    const three = code.slice(i, i + 3),
      two = code.slice(i, i + 2);
    if (NY_OPERATORS.has(three)) {
      out += span("syn-op", three);
      i += 3;
      continue;
    }
    if (NY_OPERATORS.has(two)) {
      out += span("syn-op", two);
      i += 2;
      continue;
    }
    if (/[+\-*\/%=&|^!~<>?:]/.test(c)) {
      out += span("syn-op", c);
      if (c === "=" && fnSigDepth === 1) fnSigDefault = true;
      i++;
      continue;
    }
    if (/[()[\]{},.]/.test(c)) {
      if (c === "(" && (expectFnName || expectFnLparen)) {
        expectFnName = false;
        expectFnLparen = false;
        fnSigDepth = 1;
        fnSigDefault = false;
      } else if (c === "(" && fnSigDepth > 0) {
        fnSigDepth++;
      } else if (c === ")" && fnSigDepth > 0) {
        fnSigDepth--;
        if (fnSigDepth === 0) {
          fnSigDefault = false;
          expectReturnType = true;
        }
      } else if (c === "," && fnSigDepth === 1) {
        fnSigDefault = false;
      } else if (c === "{") {
        expectReturnType = false;
      }
      out += span("syn-punc", c);
      i++;
      continue;
    }
    out += esc(c);
    i++;
  }
  return out;
}

function highlightModuleLabel(name) {
  return String(name ?? "")
    .split(".")
    .map((part) =>
      span(/^[A-Z][A-Za-z0-9_]*$/.test(part) ? "syn-type" : "syn-module", part),
    )
    .join(span("syn-punc", "."));
}

function highlightNavLabel(text, kind = "") {
  const s = String(text ?? "");
  if (kind === "module" || s.includes(".")) return highlightModuleLabel(s);
  if (
    kind === "function" ||
    kind === "extern" ||
    /^fn\s|^extern\s+fn\s/.test(s)
  )
    return highlight(s);
  if (
    kind === "struct" ||
    kind === "layout" ||
    kind === "enum" ||
    kind === "alias"
  )
    return highlight(s);
  if (kind === "constant") return span("syn-const", s);
  if (kind === "variable") return span("syn-var", s);
  return esc(s);
}

function highlightBash(code) {
  if (!code) return "";
  const rules = [
    { name: "com", regex: /(?:#[^\n]*)/ },
    { name: "str", regex: /(?:'(?:\\.|[^'])*'|"(?:\\.|[^"])*")/ },
    { name: "var", regex: /(?:\$\{[^}]+\}|\$[A-Za-z_][A-Za-z0-9_]*)/ },
    {
      name: "kw",
      regex:
        /\b(?:if|then|fi|elif|else|for|while|do|done|case|esac|in|function|export|return|exit)\b/,
    },
    { name: "num", regex: /\b\d+\b/ },
    {
      name: "call",
      regex:
        /\b(?:sudo|apt|apt-get|pacman|dnf|yum|brew|docker|podman|make|cmake|ninja|git|curl|wget|python3|python|pip|pip3|bash|sh|zsh|chmod|chown|tar|grep|rg|sed|awk)\b/,
    },
  ];
  const full = new RegExp(
    rules.map((r) => "(" + r.regex.source + ")").join("|"),
    "g",
  );
  let lastIdx = 0,
    out = "",
    m;
  while ((m = full.exec(code)) !== null) {
    out += esc(code.substring(lastIdx, m.index));
    for (let i = 0; i < rules.length; i++)
      if (m[i + 1] !== undefined) {
        out += `<span class="syn-${rules[i].name}">${esc(m[i + 1])}</span>`;
        break;
      }
    lastIdx = full.lastIndex;
  }
  return out + esc(code.substring(lastIdx));
}

// TeX in docs: $$..$$, \\[..\\], \\(..\\), \\begin{env}..\\end{env} and inline
// $..$ (no space inside the delimiters, so "$5 and $10" stays text). The
// Markdown passes would otherwise turn `*`, `_` and backticks inside math into
// markup before MathJax reads it; math is swapped for inert tokens, then put
// back (HTML-escaped when the source was raw text) after Markdown runs.
const TEX_MATH =
  /\$\$[^]+?\$\$|\\\[[^]+?\\\]|\\\([^]+?\\\)|\\begin\{([a-zA-Z*]+)\}[^]*?\\end\{\1\}|(?<![\\$\w])\$(?=[^\s$])[^$\n]+?(?<![\s\\])\$(?![\w$])/g;
function protectMath(src, escapeOnRestore) {
  const math = [];
  const text = String(src || "").replace(TEX_MATH, (m) => {
    math.push(escapeOnRestore ? esc(m) : m);
    return `NYMATHTOKEN${math.length - 1}Z`;
  });
  const restore = (html) =>
    math.length ? String(html).replace(/NYMATHTOKEN(\d+)Z/g, (_, i) => math[+i] ?? "") : html;
  return { text, restore };
}
function markdownHtml(src) {
  const { text, restore } = protectMath(src, true);
  const html = restore(marked.parse(text));
  if (!html.includes("[!WARNING]")) return DOMPurify.sanitize(html);
  const fragment = DOMPurify.sanitize(html, { RETURN_DOM_FRAGMENT: true });
  for (const quote of fragment.querySelectorAll("blockquote")) {
    const first = quote.firstElementChild?.firstChild;
    if (first?.nodeType !== Node.TEXT_NODE || !/^\[!WARNING\](?:\s|$)/.test(first.data)) continue;
    first.data = first.data.slice(10).trimStart();
    quote.classList.add("doc-warning");
    quote.setAttribute("role", "note");
    const title = document.createElement("strong");
    title.textContent = "Warning";
    quote.prepend(title);
  }
  const wrapper = document.createElement("div");
  wrapper.append(fragment);
  return wrapper.innerHTML;
}

function renderRichDocstring(text) {
  if (!text) return "";
  // Protect TeX before the small Markdown subset below (see protectMath).
  const guarded = protectMath(esc(text), false);
  let html = guarded.text;
  html = html
    .replace(/\*\*([^*]+)\*\*/g, "<b>$1</b>")
    .replace(/\*([^*]+)\*/g, "<i>$1</i>")
    .replace(/`([^`]+)`/g, "<code>$1</code>")
    .replace(/^\s*[-*]\s+(.*)$/gm, "<ul><li>$1</li></ul>")
    .replace(/<\/ul>\n<ul>/g, "\n")
    .replace(/\[\[([a-zA-Z0-9_.:(\), ]+)\]\]/g, (match, p1) => {
      const parts = p1.split("::");
      if (parts.length > 1) {
        const mod = parts[0].trim();
        const sym = parts.slice(1).join("::").trim();
        return `<a href="${routeHash(mod, sym)}" onclick="selectModule('${jsArg(mod)}', '${jsArg(sym)}');event.preventDefault();">${esc(`${mod}::${sym}`)}</a>`;
      }
      const mod = p1.trim();
      return `<a href="${routeHash(mod)}" onclick="selectModule('${jsArg(mod)}');event.preventDefault();">${esc(mod)}</a>`;
    });
  html = guarded.restore(html);
  return html;
}

function parseModuleDoc(text) {
  const info = { summary: "", keywords: [], sections: [], refs: [], markdown: "" };
  const raw = String(text ?? "").replace(/\r\n?/g, "\n");
  const lines = raw.split("\n").map((line) => line.trim());
  let intro = [];
  let section = null;
  let documentation = null;
  const topSections = new Set(
    "abstract algorithm api bigint bigrational contract encoding example examples format invariant invariants layout note notes reference references security storage".split(
      " ",
    ),
  );
  const pushIntro = (line) => {
    if (line) intro.push(line);
  };
  const pushSection = (title, body = "") => {
    section = { title, body: [] };
    if (body) section.body.push(body);
    info.sections.push(section);
  };
  const addRef = (line) => {
    const ref = String(line ?? "")
      .replace(/^[-*]\s*/, "")
      .trim();
    if (ref) info.refs.push(ref);
  };

  lines.forEach((line) => {
    if (documentation) {
      documentation.push(line);
      return;
    }
    if (!line) {
      if (
        section &&
        section.body.length &&
        section.body[section.body.length - 1] !== ""
      )
        section.body.push("");
      else if (intro.length && intro[intro.length - 1] !== "") intro.push("");
      return;
    }
    const kv = line.match(/^([A-Za-z][A-Za-z0-9 _/-]{1,40}):\s*(.*)$/);
    if (kv) {
      const key = kv[1].trim();
      const body = kv[2].trim();
      const normalized = key.toLowerCase().replace(/\s+/g, " ");
      if (normalized === "keywords") {
        info.keywords = info.keywords.concat(
          body
            .split(/[,\s]+/)
            .map((s) => s.trim())
            .filter(Boolean),
        );
        return;
      }
      if (normalized === "documentation") {
        documentation = [];
        if (body) documentation.push(body);
        return;
      }
      if (
        normalized === "reference" ||
        normalized === "references" ||
        normalized === "see also"
      ) {
        section = null;
        if (body) addRef(body);
        return;
      }
      if (topSections.has(normalized) || /^[A-Z][A-Za-z0-9 _/-]*$/.test(key)) {
        pushSection(key, body);
        return;
      }
    }
    if (/^[-*]\s*(?:https?:\/\/|www\.)/i.test(line)) {
      section = null;
      addRef(line);
      return;
    }
    if (section) section.body.push(line);
    else pushIntro(line);
  });

  info.keywords = [...new Set(info.keywords)];
  info.markdown = documentation
    ? documentation.join("\n").replace(/\n{3,}/g, "\n\n").trim()
    : "";
  info.summary = intro
    .join("\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
  info.sections = info.sections
    .map((s) => ({
      title: s.title,
      body: s.body
        .join("\n")
        .replace(/\n{3,}/g, "\n\n")
        .trim(),
    }))
    .filter((s) => s.title || s.body);
  return info;
}

const normalizeTag = (tag) =>
  String(tag ?? "")
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9_.+-]+/g, "-")
    .replace(/^-+|-+$/g, "");

function parsedModuleDoc(modOrText) {
  if (modOrText && typeof modOrText === "object") {
    if (!modOrText._parsed_doc)
      modOrText._parsed_doc = parseModuleDoc(modOrText.module_doc);
    return modOrText._parsed_doc;
  }
  return parseModuleDoc(modOrText);
}

function moduleDocSummary(modOrText) {
  const parsed = parsedModuleDoc(modOrText);
  if (parsed.summary)
    return parsed.summary.split(/\n\n+/)[0].replace(/\n+/g, " ");
  const firstSection = parsed.sections.find((s) => s.body);
  if (firstSection)
    return firstSection.body.split(/\n\n+/)[0].replace(/\n+/g, " ");
  return moduleFallbackSummary(modOrText);
}

function moduleFallbackSummary(modOrText) {
  return "";
}

function renderModuleDoc(modOrText) {
  const doc = parsedModuleDoc(modOrText);
  if (
    !doc.summary &&
    !doc.keywords.length &&
    !doc.sections.length &&
    !doc.refs.length
  )
    return "";
  const linkRef = (ref) => {
    const m = String(ref ?? "").match(/https?:\/\/[^\s)]+|www\.[^\s)]+/i);
    if (!m) return esc(ref);
    const href = m[0].startsWith("www.") ? `https://${m[0]}` : m[0];
    return `${esc(ref.slice(0, m.index))}<a href="${esc(href)}" rel="noopener noreferrer">${esc(m[0])}${icon("external", "ico ico-xs")}</a>${esc(ref.slice(m.index + m[0].length))}`;
  };
  let html = `<div class="module-doc-panel">`;
  if (doc.keywords.length) {
    html += `<div class="module-keywords"><span>KEYWORDS</span>${doc.keywords
      .map((k) => {
        const tag = normalizeTag(k);
        return `<a class="module-keyword-chip" href="${routeHash("tag", tag)}" data-select-tag="${esc(tag)}"><code>${esc(k)}</code></a>`;
      })
      .join("")}</div>`;
  }
  if (doc.summary)
    html += `<div class="module-summary">${renderRichDocstring(doc.summary)}</div>`;
  if (doc.markdown)
    html += `<div class="module-doc-markdown markdown-content">${markdownHtml(doc.markdown)}</div>`;
  doc.sections.forEach((section) => {
    html += `<div class="module-doc-section"><div class="module-doc-title">${esc(section.title)}</div><div class="module-doc-body">${renderRichDocstring(section.body)}</div></div>`;
  });
  if (doc.refs.length) {
    html += `<div class="module-doc-section"><div class="module-doc-title">References</div><ul class="module-ref-list">`;
    doc.refs.forEach((ref) => {
      html += `<li>${linkRef(ref)}</li>`;
    });
    html += `</ul></div>`;
  }
  return html + `</div>`;
}

function addModuleToNavTree(tree, mod) {
  let currentNode = tree;
  (mod.path || []).forEach((component, index) => {
    if (!currentNode[component]) currentNode[component] = { _modules: [] };
    if (index === mod.path.length - 1)
      currentNode[component]._modules.push(mod);
    currentNode = currentNode[component];
  });
}

function addModuleToCategoryCache(mod) {
  const parts = String(mod.name || "").split(".");
  for (let i = 1; i <= parts.length; i++) {
    const path = parts.slice(0, i).join(".");
    if (!categoryModulesByPath.has(path)) categoryModulesByPath.set(path, []);
    categoryModulesByPath.get(path).push(mod);
  }
}

function sortNavTree(node) {
  if (!node) return;
  if (node._modules) node._modules.sort((a, b) => a.name.localeCompare(b.name));
  Object.keys(node).forEach((key) => {
    if (key !== "_modules") sortNavTree(node[key]);
  });
}

function buildDocTree(docs) {
  const makeNode = (path) => ({ path, entries: [], children: new Map() });
  const root = makeNode("");
  docs.forEach((doc) => {
    const parts = String(doc.name || "")
      .split("/")
      .filter(Boolean);
    if (!parts.length) return;
    let node = root;
    for (let i = 0; i < parts.length - 1; i++) {
      const key = parts[i];
      let child = node.children.get(key);
      if (!child) {
        child = makeNode(parts.slice(0, i + 1).join("/"));
        node.children.set(key, child);
        node.entries.push({ type: "group", key, node: child });
      }
      node = child;
    }
    node.entries.push({ type: "doc", doc });
  });
  return root;
}

function initDataIndexes() {
  apiModuleList = [];
  navTreeCache = {};
  categoryModulesByPath = new Map();
  overviewModule = null;
  data.forEach((m) => {
    if (m.name === "Overview") overviewModule = m;
    else apiModuleList.push(m);
    m._sortedSymbols = (m.symbols || [])
      .slice()
      .sort((a, b) => a.name.localeCompare(b.name));
    moduleByName.set(m.name, m);
    (m.markdown_docs || []).forEach((doc) =>
      markdownDocByName.set(doc.name, doc),
    );
    addModuleToNavTree(navTreeCache, m);
    if (m.name !== "Overview") addModuleToCategoryCache(m);
    const parts = String(m.name || "").split(".");
    let prefix = "";
    parts.forEach((part, index) => {
      prefix = index === 0 ? part : `${prefix}.${part}`;
      if (index < parts.length - 1) categorySet.add(prefix);
    });

    const doc = parsedModuleDoc(m);
    const tags = [
      ...new Set((doc.keywords || []).map(normalizeTag).filter(Boolean)),
    ].sort();
    m.tags = tags;
    tags.forEach((tag) => {
      if (!tagIndex.has(tag)) tagIndex.set(tag, []);
      tagIndex.get(tag).push(m);
    });
  });
  sortNavTree(navTreeCache);
  markdownDocsCache = sortMarkdownDocs(
    overviewModule ? overviewModule.markdown_docs : [],
  ).filter(
    (doc) => !isOverviewDoc(doc) && markdownDocMeta(doc).overview,
  );
  docTreeCache = buildDocTree(
    markdownDocsCache.filter((d) => d.name !== "NY" && d.name !== "NYTRIX"),
  );
  tagEntries = Array.from(tagIndex.entries())
    .map(([tag, modules]) => ({
      tag,
      modules: modules.slice().sort((a, b) => a.name.localeCompare(b.name)),
    }))
    .sort((a, b) => a.tag.localeCompare(b.tag));

  searchRows = [];
  apiModuleList.forEach((m) => {
    searchRows.push({
      type: "module",
      mod: m.name,
      id: null,
      name: m.name,
      kind: "module",
      haystack:
        `${m.name} ${(m.tags || []).join(" ")} ${moduleDocSummary(m)} ${m.module_doc || ""}`.toLowerCase(),
    });
    (m.symbols || []).forEach((s) =>
      searchRows.push({
        type: "symbol",
        mod: m.name,
        id: s.id,
        name: s.name,
        kind: s.kind,
        symbol: s,
        haystack:
          `${m.name} ${(m.tags || []).join(" ")} ${s.id || ""} ${s.name || ""} ${s.kind || ""} ${s.sig || ""} ${s.doc || ""} ${(s.imports || []).join(" ")}`.toLowerCase(),
      }),
    );
  });
  markdownDocByName.forEach((doc) => {
    searchRows.push({
      type: "doc",
      mod: doc.name,
      id: null,
      name: markdownDocLabel(doc),
      kind: "doc",
      doc,
      haystack:
        `${doc.name} ${doc.title || ""} ${stripDocText(doc.html)}`.toLowerCase(),
    });
  });
}

function searchTerms(query) {
  return String(query || "")
    .trim()
    .toLowerCase()
    .split(/[\s,;]+/)
    .map((term) => term.trim())
    .filter(Boolean);
}

function searchScore(row, query, terms) {
  if (!terms.length) return -1;
  const haystack = row.haystack || "";
  for (const term of terms) {
    if (!haystack.includes(term)) return -1;
  }

  const raw = String(query || "").trim().toLowerCase();
  const name = String(row.name || "").toLowerCase();
  const mod = String(row.mod || "").toLowerCase();
  const id = String(row.id || "").toLowerCase();
  const kindBoost = row.type === "module" ? 80 : row.type === "symbol" ? 45 : 20;
  let score = kindBoost;

  if (name === raw || mod === raw || id === raw) score += 1200;
  else if (name.startsWith(raw) || mod.startsWith(raw) || id.startsWith(raw))
    score += 800;
  else if (name.includes(raw) || mod.includes(raw) || id.includes(raw))
    score += 500;
  else if (haystack.includes(raw)) score += 180;

  for (const term of terms) {
    if (name === term || mod === term || id === term) score += 260;
    else if (
      name.startsWith(term) ||
      mod.startsWith(term) ||
      id.startsWith(term)
    )
      score += 150;
    else if (name.includes(term) || mod.includes(term) || id.includes(term))
      score += 80;
  }

  const first = haystack.indexOf(raw);
  if (first >= 0) score += Math.max(0, 80 - Math.min(first, 80));
  return score;
}

const getArgs = (sig) => (sig || "").match(/\((.*)\)/)?.[1]?.trim() || "";
const ROUTE_NAME_RE = /^[A-Za-z0-9_.]+$/;
const ROUTE_SYMBOL_RE = /^[A-Za-z0-9_.:-]+$/;
const SOURCE_SYMBOL_ID = "__source";

function symbolBaseName(symbol) {
  const id = String((symbol && symbol.id) || "").trim();
  if (id) return id;
  return String((symbol && symbol.name) || "")
    .replace(/^(?:fn|def|mut|extern)\s+/, "")
    .split(/[(:\s]/)[0]
    .trim();
}

function isInternalSymbol(symbol) {
  return symbolBaseName(symbol).startsWith("_");
}

function moduleInternalSymbolCount(mod) {
  return ((mod && mod._sortedSymbols) || []).filter(isInternalSymbol).length;
}

function moduleVisibleSymbols(mod) {
  const syms = (mod && mod._sortedSymbols) || [];
  return showInternalSymbols ? syms : syms.filter((s) => !isInternalSymbol(s));
}

function setInternalSymbolsVisible(open) {
  showInternalSymbols = Boolean(open);
  try {
    localStorage.setItem(
      INTERNAL_SYMBOLS_STORAGE_KEY,
      showInternalSymbols ? "1" : "0",
    );
  } catch {}
}

function selectedSymbol(mod, symbolNameOrId) {
  if (!mod || !symbolNameOrId) return null;
  return (
    (mod.symbols || []).find(
      (s) => s.id === symbolNameOrId || s.name === symbolNameOrId,
    ) || null
  );
}

function resolveRouteName(name) {
  const raw = String(name ?? "").trim();
  if (raw === "Overview") return raw;
  // Old links to the duplicate HTTP/3 preamble.
  if (["os", "os.net", "os.net.h3"].includes(raw) && moduleByName.has("core." + raw))
    return "core." + raw;
  /* README is the compatibility route used by the repository badge and by
   * older links. The website's README is the overview page; the practical
   * root README is included there as an appendix, not a separate page. */
  if (raw === "README") return "Overview";
  if (raw === "Tags" || raw === "tags") return "Tags";
  const doc = markdownDocByName.get(raw);
  if (doc) return doc.name;
  const mod = moduleByName.get(raw);
  if (mod) return mod.name;
  if (ROUTE_NAME_RE.test(raw) && categorySet.has(raw)) return raw;
  return null;
}

function resolveRouteSymbol(moduleName, symbolNameOrId) {
  if (!symbolNameOrId) return null;
  const raw = String(symbolNameOrId).trim();
  if (!ROUTE_SYMBOL_RE.test(raw)) return null;
  const mod = moduleByName.get(moduleName);
  if (!mod || !mod.symbols) return raw;
  const sym = mod.symbols.find((s) => s.id === raw || s.name === raw);
  return sym ? sym.id : raw;
}

function splitDocHref(rawHref) {
  const raw = String(rawHref ?? "").trim();
  const hash = raw.indexOf("#");
  return {
    path: hash >= 0 ? raw.slice(0, hash) : raw,
    anchor: hash >= 0 ? decodeRouteHash(raw.slice(hash + 1)) : "",
  };
}

function isExternalHref(rawHref) {
  const href = String(rawHref ?? "").trim();
  return /^(?:[a-z][a-z0-9+.-]*:|\/\/)/i.test(href);
}

function docRouteFromHref(rawHref, baseRoute) {
  const href = String(rawHref ?? "").trim();
  if (!href || isExternalHref(href)) return null;

  const { path, anchor } = splitDocHref(href);
  if (!path) return { route: baseRoute || current || "Overview", anchor };

  let cleanPath = path.split("?")[0].replace(/\\/g, "/").trim();
  try {
    cleanPath = decodeURIComponent(cleanPath);
  } catch {
    /* keep original spelling */
  }

  cleanPath = cleanPath.replace(/^\/+/, "").replace(/^(?:etc\/)?docs\//, "");
  cleanPath = cleanPath.replace(/\/index(?:\.html?)?$/i, "");
  cleanPath = cleanPath.replace(/\.(?:md|html?)$/i, "");
  if (!cleanPath) return { route: baseRoute || "Overview", anchor };

  /* Repository Markdown links are authored relative to the checkout, while
   * the generated manual is a single-page app. Keep the two README spellings
   * on the landing route so old badges and manual links cannot escape the
   * site or open the duplicate root README page. */
  if (cleanPath === "README" || cleanPath === "docs/README" ||
      cleanPath === "etc/docs/README")
    return { route: "Overview", anchor };

  const rootDocPath = /^(?:learn|spec)\//.test(cleanPath);
  const absolute =
    path.startsWith("/") || path.startsWith("docs/") ||
    path.startsWith("etc/docs/") || rootDocPath;
  const baseParts = absolute
    ? []
    : String(baseRoute || "")
        .split("/")
        .filter(Boolean)
        .slice(0, -1);
  const parts = baseParts;
  cleanPath.split("/").forEach((part) => {
    if (!part || part === ".") return;
    if (part === "..") parts.pop();
    else parts.push(part);
  });

  let route = parts.join("/");
  route = route.replace(/^(?:etc\/)?docs\//, "");
  if (markdownDocByName.has(route)) return { route, anchor };
  if (moduleByName.has(route) || categorySet.has(route))
    return { route, anchor };
  return null;
}

function rewriteMarkdownDocLinks() {
  document
    .querySelectorAll(".markdown-content a[href], .html-content a[href], .hero-guide a[href]")
    .forEach((link) => {
      const section = link.closest(".md-section");
      const baseRoute = (section && section.dataset.docRoute) || current || "";
      const rawHref = link.getAttribute("href") || "";
      // The manual generator expands some Markdown links to repository
      // URLs. Film assets exist only in the generated site.
      const media = rawHref.match(/^(?:https:\/\/github\.com\/nytrix-lang\/nytrix\/blob\/main\/etc\/|\.\.\/\.\.\/)(assets\/website\/(?:overview|knot|rendering\/clips\/[\w-]+)\.webm)$/);
      if (media) {
        link.setAttribute("href", media[1].endsWith("/knot.webm") ? media[1] : filmSource(media[1]));
        return;
      }
      const { path } = splitDocHref(rawHref);
      const projectPath = path.replace(/^\.\//, "").replace(/^\//, "");
      if (projectPath.toLowerCase() === "license") {
        link.setAttribute(
          "href",
          "https://github.com/nytrix-lang/nytrix/blob/main/LICENSE",
        );
        link.setAttribute("target", "_blank");
        link.setAttribute("rel", "noopener noreferrer");
        return;
      }
      const resolved = docRouteFromHref(rawHref, baseRoute);
      if (resolved && resolved.route) {
        link.dataset.docRoute = resolved.route;
        if (resolved.anchor) link.dataset.docAnchor = resolved.anchor;
        link.setAttribute("href", routeHash(resolved.route, resolved.anchor));
        return;
      }
      if (rawHref.startsWith("#")) {
        link.dataset.docAnchor = decodeRouteHash(rawHref.slice(1));
        return;
      }
      if (isExternalHref(rawHref)) {
        link.setAttribute("target", "_blank");
        link.setAttribute("rel", "noopener noreferrer");
      } else {
        const source = new URL(rawHref, `https://repo.invalid/etc/docs/${baseRoute}.md`);
        if (source.pathname.startsWith("/etc/assets/website/")) {
          link.setAttribute("href", source.pathname.slice(5) + source.hash);
          return;
        }
        if (/^\/(?:src|lib|etc|docs\/info)\//.test(source.pathname)) {
          const kind = source.pathname.endsWith("/") ? "tree" : "blob";
          link.setAttribute(
            "href",
            `https://github.com/nytrix-lang/nytrix/${kind}/main${source.pathname}${source.hash}`,
          );
          link.setAttribute("target", "_blank");
          link.setAttribute("rel", "noopener noreferrer");
        }
      }
    });
}

function copyText(t, btn) {
  const text = String(t ?? "");
  const done = () => {
    if (btn.dataset.copyPending) return;
    btn.dataset.copyPending = "1";
    const old = btn.innerHTML;
    btn.innerHTML = `${icon("check", "ico ico-xs")}<span>OK</span>`;
    setTimeout(() => {
      btn.innerHTML = old;
      delete btn.dataset.copyPending;
    }, 1000);
  };
  if (navigator.clipboard && navigator.clipboard.writeText) {
    navigator.clipboard
      .writeText(text)
      .then(done)
      .catch(() => copyTextFallback(text, done));
  } else copyTextFallback(text, done);
}

function copyTextFallback(text, done) {
  const ta = document.createElement("textarea");
  ta.value = text;
  ta.setAttribute("readonly", "");
  ta.style.position = "fixed";
  ta.style.opacity = "0";
  document.body.appendChild(ta);
  ta.select();
  try {
    document.execCommand("copy");
  } catch {
    /* best effort for local file previews */
  }
  ta.remove();
  if (done) done();
}

function isDesktopNav() {
  return window.matchMedia && window.matchMedia("(min-width: 1040px)").matches;
}

function clearDesktopNavTimer() {
  if (!navHideTimer) return;
  clearTimeout(navHideTimer);
  navHideTimer = null;
}

function clearMobileNavState() {
  const aside = $("aside"),
    main = $("content-area"),
    backdrop = $("backdrop"),
    hamburger = $("hamburger");
  if (aside) aside.classList.remove("active");
  if (main) main.classList.remove("aside-active");
  if (backdrop) backdrop.classList.remove("active");
  if (hamburger) {
    hamburger.classList.remove("active");
    hamburger.setAttribute("aria-expanded", "false");
  }
}

function setDesktopNav(open) {
  const trigger = $("dock-trigger");
  if (!isDesktopNav()) {
    document.body.classList.remove("nav-open");
    if (trigger) trigger.setAttribute("aria-expanded", "false");
    return;
  }
  clearDesktopNavTimer();
  clearMobileNavState();
  const next = Boolean(open);
  document.body.classList.toggle("nav-open", next);
  if (trigger) trigger.setAttribute("aria-expanded", String(next));
}

function isDesktopNavHeld() {
  const aside = $("aside"),
    trigger = $("dock-trigger");
  const active = document.activeElement;
  return Boolean(
    (aside &&
      (aside.matches(":hover") ||
        aside.matches(":focus-within") ||
        (active && aside.contains(active)))) ||
    (trigger && trigger.matches(":hover")),
  );
}

function scheduleDesktopNavClose(delay = 360) {
  clearDesktopNavTimer();
  if (!isDesktopNav()) return;
  navHideTimer = setTimeout(() => {
    if (!isDesktopNavHeld()) setDesktopNav(false);
    navHideTimer = null;
  }, delay);
}

function setupDesktopNav() {
  const aside = $("aside"),
    trigger = $("dock-trigger"),
    main = $("content-area");
  const open = () => setDesktopNav(true);
  const close = () => scheduleDesktopNavClose();

  if (trigger) {
    trigger.addEventListener("mouseenter", open);
    trigger.addEventListener("mouseleave", close);
    trigger.addEventListener("focus", open);
    trigger.addEventListener("blur", close);
    trigger.addEventListener("click", open);
    trigger.addEventListener("keydown", (event) => {
      if (event.key !== "Enter" && event.key !== " ") return;
      event.preventDefault();
      setDesktopNav(!document.body.classList.contains("nav-open"));
    });
  }
  if (aside) {
    aside.addEventListener("mouseenter", open);
    aside.addEventListener("mouseleave", close);
    aside.addEventListener("focusin", open);
    aside.addEventListener("focusout", close);
  }
  if (main)
    main.addEventListener("mouseenter", () => scheduleDesktopNavClose(180));
  // Clicking the player while the sidebar is open only dismisses the sidebar;
  // it must not also toggle playback on the click that closes navigation.
  document.addEventListener("click", (event) => {
    const sidebar = $("aside");
    const open = (isDesktopNav() && document.body.classList.contains("nav-open")) ||
      Boolean(sidebar && sidebar.classList.contains("active"));
    if (!open || (sidebar && sidebar.contains(event.target))) return;
    const player = event.target && event.target.closest &&
      event.target.closest(".tour-media video, .slideshow-stage video, .video-controls");
    if (!player) return;
    if (isDesktopNav()) setDesktopNav(false);
    else if (sidebar && sidebar.classList.contains("active")) toggleSidebar();
    event.preventDefault();
    event.stopPropagation();
    event.stopImmediatePropagation();
  }, true);
  window.addEventListener("resize", () => {
    if (isDesktopNav())
      setDesktopNav(document.body.classList.contains("nav-open"));
    else {
      clearDesktopNavTimer();
      document.body.classList.remove("nav-open");
    }
  });
}

function toggleNavCategory(categoryId) {
  const categoryElement = $(categoryId);
  const gtitleElement = categoryElement.previousElementSibling;
  const expanded = categoryElement.classList.toggle("active");
  gtitleElement.classList.toggle("active", expanded);
  gtitleElement.classList.toggle("open", expanded);
  const control = gtitleElement.matches("button")
    ? gtitleElement
    : gtitleElement.querySelector(".nav-toggle");
  control.setAttribute("aria-expanded", String(expanded));
}

function toggleNavModule(moduleId, moduleName = null) {
  const moduleElement = $(moduleId);
  if (!moduleElement) return;
  if (!moduleElement.classList.contains("active") && moduleName && !moduleElement.dataset.loaded) {
    const mod = moduleByName.get(moduleName);
    if (mod) {
      const depth = Number(moduleElement.dataset.symbolDepth || "0");
      moduleElement.innerHTML = renderSymbolNavItems(mod, depth);
      moduleElement.dataset.loaded = "1";
    }
  }
  toggleNavCategory(moduleId);
}

function toggleOverviewModule(moduleId) {
  const moduleElement = $(moduleId);
  const cardRowElement = moduleElement.previousElementSibling;
  if (moduleElement.classList.contains("active")) {
    moduleElement.classList.remove("active");
    cardRowElement.classList.remove("active");
  } else {
    moduleElement.classList.add("active");
    cardRowElement.classList.add("active");
  }
}

function toggleSidebar() {
  const asideElement = $("aside"),
    mainElement = $("content-area"),
    backdrop = $("backdrop"),
    hamburger = $("hamburger");
  if (isDesktopNav()) {
    const nextOpen = !document.body.classList.contains("nav-open");
    setDesktopNav(nextOpen);
    return;
  }
  if (asideElement && mainElement) {
    const isActive = asideElement.classList.toggle("active");
    mainElement.classList.toggle("aside-active");
    if (backdrop) backdrop.classList.toggle("active", isActive);
    if (hamburger) {
      hamburger.classList.toggle("active", isActive);
      hamburger.setAttribute("aria-expanded", isActive ? "true" : "false");
    }
  }
}

function tagEntriesByWeight(limit = null) {
  const entries = tagEntries.slice().sort((a, b) => {
    const n = b.modules.length - a.modules.length;
    return n || a.tag.localeCompare(b.tag);
  });
  return limit == null ? entries : entries.slice(0, limit);
}

const PRIMARY_TAGS = [
  "core", "runtime", "primitives", "containers", "list", "dict", "set",
  "tuple", "range", "string", "bytes", "assert", "reflection", "queue",
  "memory",
  "os", "filesystem", "path", "process", "subprocess", "io", "time",
  "thread", "async", "parallel", "atomic", "hardware",
  "math", "crypto", "ui", "parse", "input", "networking", "sound", "pattern",
];

function primaryTagEntries() {
  const byName = new Map(tagEntries.map((entry) => [entry.tag, entry]));
  return PRIMARY_TAGS.map((tag) => byName.get(tag)).filter(Boolean);
}

function isOverviewDoc(doc) {
  return Boolean(doc && doc.overview === true);
}

function renderTagSection(depth = 0) {
  if (!tagEntries.length) return "";
  const tagId = "nav-tags";
  const active = current === "Tags" || (current && current.startsWith("tag::"));
  const open = Boolean(active);
  const currentTag =
    current && current.startsWith("tag::") ? current.slice(5) : "";
  const visible = primaryTagEntries();
  if (currentTag && !visible.some((entry) => entry.tag === currentTag)) {
    const selected = tagEntries.find((entry) => entry.tag === currentTag);
    if (selected) visible.unshift(selected);
  }
  // One row: the label toggles the chip cloud, the count opens the full tag
  // index, and the chevron mirrors the toggle.
  let html = `<div class="gtitle is-folder is-root collapsible tags-head ${active ? "active" : open ? "open" : ""}" style="--nav-depth: ${depth};"><button type="button" class="nav-label tags-toggle" aria-controls="${tagId}" aria-expanded="${open}" onclick="toggleNavCategory('${tagId}')">${icon("tag", "ico nav-ico")}<span>TAGS</span></button><a class="tag-count tag-count-link ${current === "Tags" ? "active" : ""}" href="${routeHash("tags")}" aria-label="All ${tagEntries.length} tags" aria-current="${current === "Tags" ? "page" : "false"}" onclick="selectTagIndex();event.preventDefault();">${tagEntries.length}</a><button type="button" class="nav-toggle" aria-label="Toggle tags" aria-controls="${tagId}" aria-expanded="${open}" onclick="toggleNavCategory('${tagId}')">${collapseIcon()}</button></div>`;
  html += `<div id="${tagId}" class="collapsible-content ${open ? "active" : ""}" style="--nav-depth: ${depth};">`;
  html += `<div class="tag-nav-cloud" style="--nav-depth: ${depth + 1};">`;
  visible.forEach((entry) => {
    const itemActive = current === `tag::${entry.tag}`;
    html += `<a class="tag-nav-chip ${itemActive ? "active" : ""}" href="${routeHash("tag", entry.tag)}" onclick="selectTag('${jsArg(entry.tag)}');event.preventDefault();">${icon("tag", "ico ico-xs")}<span class="tag-nav-name">${esc(entry.tag)}</span><span class="tag-nav-count">${entry.modules.length}</span></a>`;
  });
  return html + `</div></div>`;
}

function renderSourceNavItem(mod, depth) {
  if (!mod || !mod.source) return "";
  const sourceCurrent = current === `${mod.name}::${SOURCE_SYMBOL_ID}`;
  return `<a class="item is-source ${sourceCurrent ? "active" : ""}" aria-current="${sourceCurrent ? "page" : "false"}" href="${routeHash(mod.name, SOURCE_SYMBOL_ID)}" onclick="selectModule('${jsArg(mod.name)}', '${SOURCE_SYMBOL_ID}');event.preventDefault();" style="--nav-depth: ${depth};"><span class="nav-label">${icon("file_code", "ico nav-ico")}<span>Source</span></span></a>`;
}

function renderSymbolNavItems(mod, depth) {
  const sourceItem = renderSourceNavItem(mod, depth);
  const symbolItems = moduleVisibleSymbols(mod)
    .map((s) => {
      const symbolPart =
        current && current.includes("::") ? current.split("::")[1] : "";
      const isSymbolCurrent =
        current &&
        current.split("::")[0] === mod.name &&
        (symbolPart === s.name || symbolPart === s.id);
      const isFunction = s.kind === "function";
      return `<a class="item ${isSymbolCurrent ? "active" : ""} ${isFunction ? "is-function" : ""}" aria-current="${isSymbolCurrent ? "page" : "false"}" href="${routeHash(mod.name, s.id)}" onclick="selectModule('${jsArg(mod.name)}', '${jsArg(s.id)}');event.preventDefault();" style="--nav-depth: ${depth};"><span class="nav-label">${icon(isFunction ? "code" : "box", "ico nav-ico")}<span>${highlightNavLabel(s.name, s.kind)}</span></span></a>`;
    })
    .join("");
  return sourceItem + symbolItems;
}

function renderNav() {
  const overviewMod = overviewModule;
  const mdDocs = markdownDocsCache;
  const infoDocs = mdDocs.filter((d) => d.name === "NY" || d.name === "NYTRIX");
  const miscDocs = mdDocs.filter((d) => d.name !== "NY" && d.name !== "NYTRIX");

  function sortedDocEntries(entries) {
    const groupRank = (key) => {
      const order = ["learn", "spec"];
      const idx = order.indexOf(String(key || "").toLowerCase());
      return idx === -1 ? 20 : idx;
    };
    const docRank = (doc) => {
      const order = ["CHANGELOG", "README"];
      const name = String((doc && doc.name) || "");
      const idx = order.indexOf(name);
      if (idx !== -1) return idx;
      const priority = MARKDOWN_DOC_PRIORITY.indexOf(name);
      return priority === -1 ? 100 : 20 + priority;
    };
    return entries.slice().sort((a, b) => {
      if (a.type !== b.type) return a.type === "group" ? -1 : 1;
      if (a.type === "group") {
        const ra = groupRank(a.key),
          rb = groupRank(b.key);
        if (ra !== rb) return ra - rb;
        return String(a.key || "").localeCompare(String(b.key || ""));
      }
      const ra = docRank(a.doc),
        rb = docRank(b.doc);
      if (ra !== rb) return ra - rb;
      return String((a.doc && a.doc.name) || "").localeCompare(
        String((b.doc && b.doc.name) || ""),
      );
    });
  }

  function renderMarkdownDocTree(node, depth) {
    let html = "";
    sortedDocEntries(node.entries).forEach((entry) => {
      if (entry.type === "doc") {
        const doc = entry.doc;
        const itemActive = current === doc.name;
        const label = String(doc.name || "").includes("/")
          ? docLeafTitle(doc)
          : docTitle(doc);
        html += `<a class="item ${itemActive ? "active" : ""}" aria-current="${itemActive ? "page" : "false"}" href="${routeHash(doc.name)}" onclick="selectModule('${jsArg(doc.name)}');event.preventDefault();" style="--nav-depth: ${depth};"><span class="nav-label">${icon(docIconName(doc.name), "ico nav-ico")}<span>${label}</span></span></a>`;
        return;
      }
      const groupPath = entry.node.path;
      const groupId = `nav-doc-${groupPath.replace(/[^a-zA-Z0-9]/g, "_")}-${depth}`;
      const active =
        Boolean(current && (current === groupPath || current.startsWith(groupPath + "/")));
      html += `<button type="button" class="gtitle is-folder collapsible ${active ? "active" : ""}" style="--nav-depth: ${depth};" aria-controls="${groupId}" aria-expanded="${Boolean(active)}" onclick="toggleNavCategory('${groupId}')"><span class="nav-label">${icon("folder", "ico nav-ico")}<span>${docSegmentNavTitle(entry.key)}</span></span>${collapseIcon()}</button>`;
      html += `<div id="${groupId}" class="collapsible-content ${active ? "active" : ""}" style="--nav-depth: ${depth};">`;
      html += renderMarkdownDocTree(entry.node, depth + 1);
      html += `</div>`;
    });
    return html;
  }

  function renderInfoSection(depth) {
    if (!infoDocs.length) return "";
    const infoId = `nav-info-${depth}`;
    const infoActive = infoDocs.some((doc) => doc.name === current);
    let html = "";
    html += `<button type="button" class="gtitle is-folder ${depth === 0 ? "is-root" : ""} collapsible ${infoActive ? "active" : ""}" style="--nav-depth: ${depth};" aria-controls="${infoId}" aria-expanded="${infoActive}" onclick="toggleNavCategory('${infoId}')"><span class="nav-label">${icon("info", "ico nav-ico")}<span>INFO</span></span>${collapseIcon()}</button>`;
    html += `<div id="${infoId}" class="collapsible-content ${infoActive ? "active" : ""}" style="--nav-depth: ${depth};">`;
    infoDocs.forEach((doc) => {
      const itemActive = current === doc.name;
      html += `<a class="item ${itemActive ? "active" : ""}" aria-current="${itemActive ? "page" : "false"}" href="${routeHash(doc.name)}" onclick="selectModule('${jsArg(doc.name)}');event.preventDefault();" style="--nav-depth: ${depth + 1};"><span class="nav-label">${icon(docIconName(doc.name), "ico nav-ico")}<span>${docTitle(doc)}</span></span></a>`;
    });
    html += `</div>`;
    return html;
  }

  function renderTree(node, depth = 0, currentPath = "") {
    let nodeHtml = "";
    const sortedKeys = Object.keys(node).sort((a, b) => {
      const priority = [
        "Home",
        "README",
        "LANGUAGE",
        "NY",
        "NYTRIX",
        "PROPOSALS",
        "DOCKER",
      ];
      const ia = priority.indexOf(a),
        ib = priority.indexOf(b);
      if (ia !== -1 && ib !== -1) return ia - ib;
      if (ia !== -1) return -1;
      if (ib !== -1) return 1;
      return a.localeCompare(b);
    });

    sortedKeys.forEach((key) => {
      if (key === "_modules") return;

      const newPath = currentPath ? `${currentPath}.${key}` : key;
      const currentCategory = node[key];
      const categoryId = `nav-cat-${newPath.replace(/[^a-zA-Z0-9]/g, "_")}-${depth}`;
      const isPathActive =
        current &&
        (current === newPath ||
          current.startsWith(newPath + ".") ||
          current.startsWith(newPath + "::"));

      if (key === "Home") {
        const isActive =
          depth === 0 ||
          current === "Overview" ||
          (overviewMod &&
            overviewMod.markdown_docs.some((d) => d.name === current));
        const hasHomeDocs = miscDocs.length > 0 || infoDocs.length > 0;
        // At the root, Home is not a folder of its own: its groups (Learn,
        // Specification, ...) and pages sit directly in the sidebar.
        if (depth === 0) {
          if (hasHomeDocs) {
            const homeDocTree = docTreeCache || buildDocTree(miscDocs);
            nodeHtml += renderMarkdownDocTree(
              { entries: homeDocTree.entries.filter((e) => e.type === "group") },
              depth,
            );
            nodeHtml += renderMarkdownDocTree(
              { entries: homeDocTree.entries.filter((e) => e.type === "doc") },
              depth,
            );
          }
          nodeHtml += renderInfoSection(depth);
          return;
        }
        const homeTag = hasHomeDocs ? "button" : "div";
        nodeHtml += `<${homeTag} class="gtitle is-folder ${depth === 0 ? "is-root" : ""} ${hasHomeDocs ? "collapsible" : ""} ${isActive ? "active" : ""}" style="--nav-depth: ${depth};" ${hasHomeDocs ? `type="button" aria-controls="${categoryId}" aria-expanded="${Boolean(isActive)}" onclick="toggleNavCategory('${categoryId}')"` : ""}><span class="nav-label">${icon("home", "ico nav-ico")}<span>${esc(key)}</span></span>${hasHomeDocs ? collapseIcon() : ""}</${homeTag}>`;
        if (hasHomeDocs) {
          nodeHtml += `<div id="${categoryId}" class="collapsible-content ${isActive ? "active" : ""}" style="--nav-depth: ${depth};">`;
          const homeDocTree = docTreeCache || buildDocTree(miscDocs);
          const rootGroups = {
            entries: homeDocTree.entries.filter(
              (entry) => entry.type === "group",
            ),
          };
          const rootDocs = {
            entries: homeDocTree.entries.filter(
              (entry) => entry.type === "doc",
            ),
          };
          nodeHtml += renderMarkdownDocTree(rootGroups, depth + 1);
          nodeHtml += renderMarkdownDocTree(rootDocs, depth + 1);
          nodeHtml += `</div>`;
        }
        if (depth === 0) {
          nodeHtml += renderInfoSection(depth);
        }
        return;
      }

      const isDirectModule =
        currentCategory._modules.length === 1 &&
        currentCategory._modules[0].name === newPath &&
        Object.keys(currentCategory).filter((k) => k !== "_modules").length ===
          0;

      if (isDirectModule) {
        const m = currentCategory._modules[0];
        const moduleId = `nav-mod-syms-${m.name.replace(/[^a-zA-Z0-9]/g, "_")}`;
        const hasSymbols = m._sortedSymbols && m._sortedSymbols.length > 0;
        const hasNavItems = hasSymbols || Boolean(m.source);
        const isModuleCurrent =
          current && (current === m.name || current.startsWith(`${m.name}::`));
        const moduleActive = isModuleCurrent;

        nodeHtml += `<div class="gtitle is-module ${hasNavItems ? "collapsible" : ""} ${moduleActive ? "active" : ""}" style="--nav-depth: ${depth};"><a class="nav-label" aria-current="${current === m.name ? "page" : "false"}" href="${routeHash(m.name)}" onclick="selectModule('${jsArg(m.name)}');event.preventDefault();">${icon(moduleIconName(m.name), "ico nav-ico")}<span>${highlightNavLabel(key, "module")}</span></a>${hasNavItems ? `<button type="button" class="nav-toggle" aria-label="Toggle ${esc(m.name)} symbols" aria-controls="${moduleId}" aria-expanded="${Boolean(moduleActive)}" onclick="toggleNavModule('${moduleId}', '${jsArg(m.name)}')">${collapseIcon()}</button>` : ""}</div>`;
        if (hasNavItems) {
          nodeHtml += `<div id="${moduleId}" class="collapsible-content ${moduleActive ? "active" : ""}" style="--nav-depth: ${depth};" data-symbol-depth="${depth + 1}" ${moduleActive ? `data-loaded="1"` : ""}>`;
          if (moduleActive) nodeHtml += renderSymbolNavItems(m, depth + 1);
          nodeHtml += `</div>`;
        }
      } else {
        const hasChildren =
          currentCategory._modules.length > 0 ||
          Object.keys(currentCategory).some((subKey) => subKey !== "_modules");
        const isActive = isPathActive;
        // The root library namespace stays expanded on every page.
        const defaultOpen = depth === 0 && (key === "core" || key === "std");
        const isOpen = isActive || defaultOpen;
        const categoryModule = currentCategory._modules.find(
          (m) => m.name === newPath,
        );
        const navTarget = categoryModule ? categoryModule.name : newPath;

        nodeHtml += `<div class="gtitle is-folder ${depth === 0 ? "is-root" : ""} ${hasChildren ? "collapsible" : ""} ${isActive ? "active" : isOpen ? "open" : ""}" style="--nav-depth: ${depth};"><a class="nav-label" aria-current="${current === navTarget ? "page" : "false"}" href="${routeHash(navTarget)}" onclick="selectModule('${jsArg(navTarget)}');event.preventDefault();">${icon(moduleIconName(navTarget), "ico nav-ico")}<span>${highlightNavLabel(key, "module")}</span></a>${hasChildren ? `<button type="button" class="nav-toggle" aria-label="Toggle ${esc(navTarget)} namespace" aria-controls="${categoryId}" aria-expanded="${Boolean(isOpen)}" onclick="toggleNavCategory('${categoryId}')">${collapseIcon()}</button>` : ""}</div>`;
        if (hasChildren)
          nodeHtml += `<div id="${categoryId}" class="collapsible-content ${isOpen ? "active" : ""}" style="--nav-depth: ${depth};">`;

        currentCategory._modules.forEach((m) => {
          if (hasChildren && m.name === newPath) return;
          const moduleId = `nav-mod-syms-${m.name.replace(/[^a-zA-Z0-9]/g, "_")}`;
          const hasSymbols = m._sortedSymbols && m._sortedSymbols.length > 0;
          const hasNavItems = hasSymbols || Boolean(m.source);
          const isModuleCurrent =
            current &&
            (current === m.name || current.startsWith(`${m.name}::`));
          const moduleActive = isModuleCurrent;
          const moduleShortName = m.name.split(".").pop();

          if (hasNavItems) {
            nodeHtml += `<div class="gtitle is-module collapsible ${moduleActive ? "active" : ""}" style="--nav-depth: ${depth + 1};"><a class="nav-label" aria-current="${current === m.name ? "page" : "false"}" href="${routeHash(m.name)}" onclick="selectModule('${jsArg(m.name)}');event.preventDefault();">${icon(moduleIconName(m.name), "ico nav-ico")}<span>${highlightNavLabel(moduleShortName, "module")}</span></a><button type="button" class="nav-toggle" aria-label="Toggle ${esc(m.name)} symbols" aria-controls="${moduleId}" aria-expanded="${Boolean(moduleActive)}" onclick="toggleNavModule('${moduleId}', '${jsArg(m.name)}')">${collapseIcon()}</button></div>`;
            nodeHtml += `<div id="${moduleId}" class="collapsible-content ${moduleActive ? "active" : ""}" style="--nav-depth: ${depth + 1};" data-symbol-depth="${depth + 2}" ${moduleActive ? `data-loaded="1"` : ""}>`;
            if (moduleActive) nodeHtml += renderSymbolNavItems(m, depth + 2);
            nodeHtml += `</div>`;
          } else {
            nodeHtml += `<a class="item${current === m.name ? " active" : ""}" aria-current="${current === m.name ? "page" : "false"}" href="${routeHash(m.name)}" onclick="selectModule('${jsArg(m.name)}');event.preventDefault();" style="--nav-depth: ${depth + 1};"><span class="nav-label">${icon(moduleIconName(m.name), "ico nav-ico")}<span>${highlightNavLabel(moduleShortName, "module")}</span></span></a>`;
          }
        });

        nodeHtml += renderTree(currentCategory, depth + 1, newPath);
        if (hasChildren) nodeHtml += `</div>`;
      }
    });
    return nodeHtml;
  }

  const nav = $("nav");
  nav.innerHTML = renderTagSection(0) + renderTree(navTreeCache, 0, "");
  const selected = nav.querySelector('[aria-current="page"]');
  if (selected) selected.scrollIntoView({ block: "nearest", inline: "nearest" });
}

function header(title, desc, stats, symbol) {
  return `<div class="header"><div class="header-top"><div class="header-copy"><div class="mod-label">${icon(symbol, "ico ico-xs")}<span>MANUAL</span></div><div class="title">${esc(title)}</div><div class="desc">${esc(desc || "Language manual and API reference.")}</div>${stats ? `<div class="stats">${esc(stats)}</div>` : ""}</div></div></div>`;
}

function renderDocCard(doc, tone = "") {
  if (!doc) return "";
  const label = markdownDocLabel(doc);
  const route = String(doc.name || "");
  const group = route.includes("/")
    ? titleCaseSegment(route.split("/")[0])
    : "Manual";
  return `<a class="doc-card ${tone}" href="${routeHash(route)}" data-select-module="${esc(route)}"><div class="doc-card-top"><span class="card-icon">${icon(docIconName(route))}</span><div class="doc-card-kicker">${esc(group)}</div></div><div class="doc-card-title">${esc(label)}</div><p>${esc(markdownDocCardSummary(doc))}</p><div class="doc-card-route">${esc(route)}</div></a>`;
}

function renderDocGroup(title, docs, desc = "") {
  const cards = docs
    .filter(Boolean)
    .map((doc) => renderDocCard(doc))
    .join("");
  if (!cards) return "";
  return `<section class="docs-section"><div class="docs-section-head"><div><h2>${esc(title)}</h2>${desc ? `<p>${esc(desc)}</p>` : ""}</div><span>${docs.filter(Boolean).length}</span></div><div class="doc-card-grid">${cards}</div></section>`;
}

function renderProjectCard(doc) {
  if (!doc) return "";
  const route = String(doc.name || "CHANGELOG");
  return `<a class="project-card" href="${routeHash(route)}" data-select-module="${esc(route)}"><div class="project-card-icon">${icon(docIconName(route), "ico ico-lg")}</div><div><div class="doc-card-kicker">Manual</div><div class="project-card-title">${esc(markdownDocLabel(doc))}</div><p>${esc(markdownDocCardSummary(doc))}</p></div><div class="project-card-route">${esc(route)}</div></a>`;
}

function renderProjectSection(docs, title = "Project", desc = "") {
  const cards = docs.filter(Boolean).map(renderProjectCard).join("");
  if (!cards) return "";
  return `<section class="docs-section"><div class="docs-section-head"><div><h2>${esc(title)}</h2>${desc ? `<p>${esc(desc)}</p>` : ""}</div><span>${docs.filter(Boolean).length}</span></div><div class="project-card-grid">${cards}</div></section>`;
}

function renderApiCard(route, title, summary, meta = "") {
  return `<a class="api-card" href="${routeHash(route)}" data-select-module="${esc(route)}"><div class="api-card-title">${icon(moduleIconName(route), "ico api-card-ico")}<span class="syn-module">${esc(title)}</span></div><p>${esc(summary || "Source-linked reference entry.")}</p>${meta ? `<div class="api-card-meta">${esc(meta)}</div>` : ""}</a>`;
}

function renderNamespaceCard(path, modules) {
  const mod = moduleByName.get(path);
  const label = path.split(".").pop();
  const summary =
    API_NAMESPACE_SUMMARIES.get(path) ||
    (mod
      ? moduleDocSummary(mod)
      : `Open the ${path} namespace.`);
  return renderApiCard(path, label, summary, "namespace");
}

function renderModuleCard(mod) {
  return renderApiCard(
    mod.name,
    mod.name.split(".").pop(),
    moduleDocSummary(mod),
    "module",
  );
}

const SOCIAL_LINKS = [
  ["Discord", "https://discord.gg/XQDR6DZWb"],
  ["Mastodon", "https://mastodon.social/@nytrix"],
];

function renderHeroUpdates() {
  const socialLinks = SOCIAL_LINKS.map(
    ([label, href]) =>
      `<a class="hero-action hero-action-${label.toLowerCase()}" href="${esc(href)}" target="_blank" rel="me noopener noreferrer" title="Open ${esc(label)}">${icon("external", "ico ico-xs")}<span>${esc(label)}</span></a>`,
  ).join("");
  return `<div class="hero-updates" aria-label="Nytrix updates feed and social links"><a class="hero-action hero-action-github" href="https://github.com/nytrix-lang/nytrix" target="_blank" rel="noopener noreferrer" title="Open GitHub">${icon("github", "ico ico-xs")}<span>GitHub</span></a><a class="hero-action hero-action-rss" href="feed.xml" data-feed-copy rel="noopener noreferrer" title="Copy RSS feed URL" aria-label="Copy RSS feed URL">${icon("rss", "ico ico-xs")}<span>RSS</span></a>${socialLinks}</div>`;
}

function renderReferenceSection(title, desc) {
  const apiCards = ["core", "core.os", "core.math"]
    .map((route) => {
      const mod = moduleByName.get(route);
      return renderApiCard(
        route,
        route,
        mod ? moduleDocSummary(mod) : "Public standard-library facade.",
        "module",
      );
    })
    .join("");
  return `<section class="docs-section"><div class="docs-section-head"><div><h2>${esc(title)}</h2>${desc ? `<p>${esc(desc)}</p>` : ""}</div><span>API</span></div><div class="api-card-grid">${apiCards}</div></section>`;
}

function renderOverviewBody(source, sections) {
  const marker = /<!--\s*overview:cards\s+({[\s\S]*?})\s*-->/g;
  let html = "";
  let start = 0;
  let match;
  while ((match = marker.exec(source))) {
    const prose = source.slice(start, match.index);
    if (prose.trim()) html += `<section class="overview-body markdown-content">${markdownHtml(prose)}</section>`;
    try {
      const config = JSON.parse(match[1]);
      const title = String(config.title || "");
      const summary = String(config.summary || "");
      if (config.kind === "learn")
        html += renderDocGroup(title, sections.learn, summary);
      else if (config.kind === "spec")
        html += renderDocGroup(title, sections.spec, summary);
      else if (config.kind === "project")
        html += renderProjectSection(sections.project, title, summary);
      else if (config.kind === "reference")
        html += renderReferenceSection(title, summary);
    } catch (err) {
      console.warn("Invalid overview card marker", err);
    }
    start = marker.lastIndex;
  }
  const tail = source.slice(start);
  if (tail.trim()) html += `<section class="overview-body markdown-content">${markdownHtml(tail)}</section>`;
  return html;
}

/* Blocks that only make sense on the site (the quick-start grid, for one) are
 * kept inside a plain HTML comment so the GitHub preview stays clean. The site
 * unwraps the comment before rendering; any other comment stays hidden. */
function unwrapWebsiteOnlyBlock(source) {
  const text = String(source ?? "");
  const match = text.match(/^\s*<!--\s*\n?([\s\S]*?)\n?\s*-->\s*$/);
  return match ? match[1] : text;
}

const games = [
  { id: "breakout", title: "Breakout", detail: "Collisions · particle trails", keys: ["A", "D"], hint: "Launch with Space and clear the wall. R resets the board." },
  { id: "pong", title: "Pong", detail: "Fixed timesteps · interpolation", keys: ["W", "S"], hint: "Move up or down to return the ball. R resets the score." },
];

const museum = {
  id: "museum", title: "Museum", keys: ["W", "A", "S", "D"],
  hint: "Click the view to look around. Move with WASD, jump with Space and press Z in the air to flip.",
};

// Pick the codec before assigning src. Starting both downloads can exhaust
// the buffer on the fast terrain flight, especially during a chapter jump.
function filmSource(path) {
  const av1 = document.createElement("video").canPlayType('video/webm; codecs="av01.0.09M.08"');
  return av1 ? path : path.replace(/\.webm$/, ".vp9.webm");
}

// Some browsers advertise AV1 but fail to initialise the decoder. Try the
// matching VP9 file once, keeping the playhead and the user's pause state.
function handleFilmErrors(video, unavailable) {
  let playing = !video.paused;
  video.addEventListener("play", () => { playing = true; });
  video.addEventListener("pause", () => { if (!video.error) playing = false; });
  const retry = () => {
    if (!video.error) return;
    const src = video.getAttribute("src") || "";
    if (!src.endsWith(".webm") || src.endsWith(".vp9.webm")) {
      unavailable();
      return;
    }
    const position = video.currentTime;
    video.src = src.replace(/\.webm$/, ".vp9.webm");
    video.load();
    if (position > 0) video.currentTime = position;
    if (playing) video.play().catch(() => {});
  };
  video.addEventListener("error", retry);
  if (video.error) retry();
}

function renderLanguageFilm() {
  return `<section class="examples engine-tour" id="engine" aria-label="Nytrix film">
    <div class="tour-media">
      <video loop muted playsinline preload="metadata" width="2060" height="980"
        poster="assets/website/rendering/clips/intro.png" aria-label="Nytrix. Typed functions, curves, compile-time evaluation and the standard library."
        src="${filmSource("assets/website/overview.webm")}"></video>
      <a class="tour-source" href="assets/website/rendering/source/signals.ny.txt" target="_blank" rel="noopener" aria-label="Read signals.ny">Source ↗</a>
    </div>
  </section>`;
}

function renderGames() {
  const available = location.protocol === "file:" ? [] : (document.body.dataset.games || "").split(" ");
  const tiles = games.map(({ id, title, detail }) => {
    const source = available.includes(id) ? "games/" + id + "/source.ny.txt"
      : "https://github.com/nytrix-lang/nytrix/blob/main/etc/labs/demo/" + id + ".ny";
    const poster = `<img width="960" height="640" src="assets/website/${id}.png" alt="">`;
    const launch = available.includes(id)
      ? `<button class="game-cover" type="button" data-game="${id}" aria-label="Play ${title}">${poster}<span>${icon("play","ico ico-xs")}Play</span></button>`
      : `<a class="game-cover" href="${source}" aria-label="Read ${title} source">${poster}</a>`;
    return `<article>${launch}<div class="game-meta"><div><h3>${title}</h3><p>${detail}</p></div>
      <a href="${source}" target="_blank" rel="noopener" aria-label="View ${id}.ny source">.ny ${icon("external","ico ico-xs")}</a></div></article>`;
  });
  return `<div class="game-grid">${tiles.join("")}</div>`;
}

// Only the locally compiled programs may create a frame. Markdown
// remains sanitized and cannot supply an iframe URL or a permissions list.
function playGame(button) {
  const game = [museum, ...games].find(g => g.id === button.dataset.game);
  if (!game) return;
  const tour = document.querySelector(".tour-media video");
  tour?.pause();
  const dialog = document.createElement("dialog");
  dialog.className = "game-player";
  dialog.setAttribute("aria-label", game.title);
  dialog.innerHTML = `<div class="game-bar"><strong>${game.title}</strong>
    <a href="games/${game.id}/index.html" target="_blank" rel="noopener">New tab ↗</a>
    <button type="button" data-close>Close</button></div>
    <div class="game-screen"><p role="status" aria-label="Loading ${game.title}">Loading…</p></div>
    <div class="game-controls"><p>${game.hint}</p>
      ${[...game.keys, "Space"].map(key => `<button type="button" data-key="${key}">${key}</button>`).join("")}</div>`;
  document.body.append(dialog);
  const frame = document.createElement("iframe");
  const status = dialog.querySelector("[role=status]");
  frame.title = game.title;
  if (game === museum) {
    dialog.classList.add("museum-player");
    frame.allowFullscreen = true;
  }
  frame.src = "games/" + game.id + "/index.html";
  let observer;
  const close = () => dialog.close();
  dialog.addEventListener("cancel", close);
  dialog.querySelector("[data-close]").onclick = close;
  dialog.onclick = e => { if (e.target === dialog) close(); };
  const failed = () => {
    observer?.disconnect();
    clearTimeout(timeout);
    status.removeAttribute("aria-label");
    status.textContent = "Could not start the game. Check WebGL2 support or open the standalone player.";
    frame.remove();
  };
  const timeout = setTimeout(failed, game === museum ? 120000 : 30000);
  dialog.onclose = () => {
    observer?.disconnect();
    clearTimeout(timeout);
    window.removeEventListener("hashchange", close);
    dialog.remove();
    if (tour?.isConnected) tour.play().catch(() => {});
    button.focus({ preventScroll: true });
  };
  window.addEventListener("hashchange", close);
  frame.onload = () => {
    const doc = frame.contentDocument;
    const canvas = doc?.getElementById("glCanvas");
    if (!canvas) return failed();
    const ready = () => {
      if (!doc.body.classList.contains("standalone")) return failed();
      if (!Number(canvas.dataset.presented)) return;
      clearTimeout(timeout);
      observer.disconnect();
      status.remove();
      frame.classList.add("running");
      canvas.focus();
    };
    observer = new MutationObserver(ready);
    observer.observe(doc.body, { attributes: true, attributeFilter: ["class"] });
    observer.observe(canvas, { attributes: true, attributeFilter: ["data-presented"] });
    ready();
    doc.addEventListener("keydown", e => {
      if (e.key === "Escape") { e.stopPropagation(); close(); }
    }, true);
    for (const key of dialog.querySelectorAll("[data-key]")) {
      const label = key.dataset.key;
      const code = label === "Space" ? label : "Key" + label;
      const send = type => canvas.dispatchEvent(new KeyboardEvent(type, {
        code, key: code === "Space" ? " " : label, bubbles: true, cancelable: true,
      }));
      key.onpointerdown = e => {
        e.preventDefault();
        key.setPointerCapture(e.pointerId);
        send("keydown");
      };
      key.onlostpointercapture = () => send("keyup");
      key.onclick = e => {
        if (e.detail !== 0) return;
        send("keydown");
        setTimeout(() => send("keyup"), 120);
      };
    }
  };
  dialog.querySelector(".game-screen").append(frame);
  dialog.showModal();
}

function renderDocsHome(overviewMod) {
  setPageTitle("Home");
  const docs = sortMarkdownDocs(
    (overviewMod && overviewMod.markdown_docs) || [],
  ).filter((doc) => !isOverviewDoc(doc));
  const learnDocs = docs.filter((doc) => OVERVIEW_DOC_ROUTES.learn.has(doc.name));
  const specDocs = docs.filter((doc) => OVERVIEW_DOC_ROUTES.spec.has(doc.name));
  const projectDocs = docs.filter((doc) => doc.name === "CHANGELOG");
  const overviewDoc =
    (overviewMod && overviewMod.markdown_docs || []).find(
      (doc) => isOverviewDoc(doc),
    );
  const overviewParts = overviewDoc
    ? String(overviewDoc.html || "").split("<!-- overview:body -->")
    : [];
  const overviewLeadParts = overviewParts.length
    ? overviewParts[0].split("<!-- overview:quick-start -->")
    : [];
  /* The README's centered hero duplicates the site header, so the lead drops it
   * and keeps only the introduction above the quick-start marker. */
  let overviewLeadSource = overviewLeadParts.length
    ? String(overviewLeadParts[0])
    : "";
  overviewLeadSource = overviewLeadSource.split("<!-- overview:intro -->").pop()
    .split("<!-- overview:showcase -->")[0];
  const leadHeroEnd = overviewLeadSource.indexOf("</div>");
  if (leadHeroEnd >= 0)
    overviewLeadSource = overviewLeadSource.slice(
      leadHeroEnd + "</div>".length,
    );
  const quickStartSource = overviewLeadParts.length > 1
    ? unwrapWebsiteOnlyBlock(
        overviewLeadParts.slice(1).join("<!-- overview:quick-start -->"),
      )
    : "";
  /* A leading "# Title" in the site-only block is the page heading. Hoist it
   * above the introduction so the title, lead, and quick-start grid read in
   * that order instead of putting the title after the buttons. */
  let overviewHeadingSource = "";
  let quickStartBody = quickStartSource;
  const headingMatch = quickStartSource.match(/^[ \t]*#[ \t]+(.+?)[ \t]*$/m);
  if (headingMatch) {
    overviewHeadingSource = `# ${headingMatch[1]}\n\n`;
    quickStartBody =
      quickStartSource.slice(0, headingMatch.index) +
      quickStartSource.slice(headingMatch.index + headingMatch[0].length);
  }
  const overviewLeadHtml = overviewLeadParts.length
    ? markdownHtml(overviewHeadingSource + overviewLeadSource)
    : "<p>Read the manual to explore Nytrix.</p>";
  const overviewQuickStartHtml = quickStartBody.trim()
    ? markdownHtml(quickStartBody)
    : "";
  const showcaseTailSource = overviewLeadParts.length
    ? (String(overviewLeadParts[0]).split("<!-- overview:showcase -->")[1] || "")
        .replace(/<\/div>\s*/g, "")
        .trim()
    : "";
  // Keep the README as the single source of navigation labels and routes.
  // Leave any subsequent prose in the body, even if it also contains links.
  const [firstLine, ...rest] = showcaseTailSource.split("\n");
  const linkRow = /^(?:\[[^\]]+\]\([^)]+\)\s*·\s*)+\[[^\]]+\]\([^)]+\)$/.test(firstLine.trim());
  const heroGuide = linkRow
    ? `<nav class="hero-guide" aria-label="Documentation">${markdownHtml(firstLine.replace(/\s*·\s*/g, " "))}</nav>`
    : "";
  const overviewBodySource = [
    linkRow ? rest.join("\n") : showcaseTailSource,
    overviewParts.length > 1
      ? overviewParts.slice(1).join("<!-- overview:body -->")
      : "",
  ]
    .filter(Boolean)
    .join("\n\n");
  const overviewBodyHtml = renderOverviewBody(overviewBodySource, {
    learn: learnDocs,
    spec: specDocs,
    project: projectDocs,
  });
  const heroLines = String((overviewMod && overviewMod.hero_source) || "").split("\n");
  const heroSource = heroLines
    .filter((line) => !line.startsWith("#!") && !line.startsWith(";;"))
    .join("\n")
    .trim();
  const heroPanel = heroSource ? `<div class="docs-hero-aside">
    <div class="sample-bar"><span>herodoc.ny</span>
      <button class="copy" type="button" data-copy="">${icon("copy","ico ico-xs")} Copy</button>
    </div>
    <pre class="docs-example overview-hero-code"><code class="language-ny">${highlightNytrixCode(heroSource)}</code></pre>
    <div class="sample-run"><span aria-hidden="true">$</span> <code>ny herodoc.ny</code><samp>load → add → halt</samp></div></div>` : "";
  let html = '<div class="docs-home">';
  html += renderLanguageFilm();
  html += `<section class="docs-hero"><div class="docs-hero-copy overview-hero-lead">
    <div class="docs-eyebrow">Native</div>
    <div class="overview-source overview-lead markdown-content">${overviewLeadHtml}</div>
    ${overviewQuickStartHtml}
    <div class="hero-footer">${heroGuide}${renderHeroUpdates()}</div>
  </div>${heroPanel}</section>`;
  html += overviewBodyHtml;
  html += `</div>`;
  setHTML("content", html);
  const copyHero = document.querySelector(".docs-hero-aside .copy");
  if (copyHero) copyHero.dataset.copy = heroSource;
  for (const item of document.querySelectorAll(".quick-start-list div")) {
    const code = item.querySelector("code")?.textContent;
    if (!code) continue;
    const button = document.createElement("button");
    button.type = "button";
    button.title = "Copy " + code;
    button.setAttribute("aria-label", button.title);
    button.append(...item.childNodes);
    button.onclick = () => copyText(code, button);
    item.replaceWith(button);
  }
  for (const img of document.querySelectorAll(".quick-start-list img.ico")) {
    const name = img.getAttribute("src")?.match(/\/([a-z_-]+)\.svg$/)?.[1];
    if (name && ICON_MASKS) img.outerHTML = icon(name, "ico ico-xs");
  }
  for (const button of document.querySelectorAll(".examples [data-game]"))
    button.onclick = () => playGame(button);
  setupTourVideo();
  rewriteMarkdownDocLinks();
  highlightAllCodeBlocks(".markdown-content");
  highlightInlineCode(".markdown-content");
  if (window.MathJax && window.MathJax.typesetPromise)
    window.MathJax.typesetPromise();
}

function normalizeCodeBlock(code) {
  const raw = String(code ?? "")
    .replace(/\r\n?/g, "\n")
    .replace(/\t/g, "   ");
  let lines = raw.split("\n");
  while (lines.length && !lines[0].trim()) lines.shift();
  while (lines.length && !lines[lines.length - 1].trim()) lines.pop();
  const lineIndent = (line) => (line.match(/^ */) || [""])[0].length;
  const indents = lines.filter((line) => line.trim()).map(lineIndent);
  const common = indents.length ? Math.min(...indents) : 0;
  if (common > 0)
    lines = lines.map((line) => (line.trim() ? line.slice(common) : ""));
  else if (
    lines.length > 1 &&
    lines[0].trim() &&
    lineIndent(lines[0]) === 0 &&
    !/[{[(]\s*$/.test(lines[0])
  ) {
    const tailIndents = lines
      .slice(1)
      .filter((line) => line.trim())
      .map(lineIndent);
    const tailCommon = tailIndents.length ? Math.min(...tailIndents) : 0;
    if (tailCommon > 0)
      lines = [
        lines[0],
        ...lines
          .slice(1)
          .map((line) => (line.trim() ? line.slice(tailCommon) : "")),
      ];
  }
  return lines.join("\n");
}

function codeBox(code, label = "IMPLEMENTATION") {
  const s = normalizeCodeBlock(code);
  const title = String(label || "IMPLEMENTATION").toUpperCase();
  return `<div class="codebox collapsed" data-code-label="${esc(title)}"><div class="codehd"><button class="code-toggle" data-code-toggle data-code-label="${esc(title)}" aria-expanded="false">${icon("code", "ico ico-xs")}<span>SHOW ${esc(title)}</span></button><button class="copy" data-copy="${esc(s)}">${icon("copy", "ico ico-xs")}<span>COPY</span></button></div><pre><code class="language-ny">${highlight(s)}</code></pre></div>`;
}

function sourceBox(mod) {
  const source = String((mod && mod.source) || "");
  if (!source.trim()) return "";
  return `<div class="codebox sourcebox expanded" id="${SOURCE_SYMBOL_ID}" data-module-source><div class="codehd"><span class="source-label">${icon("file_code", "ico ico-xs")}<span>SOURCE</span></span><button class="copy" data-copy-source>${icon("copy", "ico ico-xs")}<span>COPY SOURCE</span></button></div><pre><code class="language-ny">${highlight(source)}</code></pre></div>`;
}

function setCodeBoxOpen(box, open) {
  const btn = box && box.querySelector("button[data-code-toggle]");
  if (!box || !btn) return;
  box.classList.toggle("expanded", open);
  box.classList.toggle("collapsed", !open);
  const label = btn.dataset.codeLabel || "IMPLEMENTATION";
  const ico = label === "SOURCE" ? "file_code" : "code";
  btn.innerHTML = `${icon(ico, "ico ico-xs")}<span>${open ? `HIDE ${label}` : `SHOW ${label}`}</span>`;
  btn.setAttribute("aria-expanded", open ? "true" : "false");
}

function toggleCode(btn) {
  const box = btn.closest(".codebox");
  if (!box) return;
  setCodeBoxOpen(box, !box.classList.contains("expanded"));
}

function setAllCode(open) {
  document
    .querySelectorAll("#content .codebox")
    .forEach((box) => setCodeBoxOpen(box, open));
}

function setSourceButtonState(btn, open) {
  if (!btn) return;
  btn.innerHTML = `${icon("file_code", "ico ico-xs")}<span>${open ? "HIDE SOURCE" : "SHOW SOURCE"}</span>`;
  btn.setAttribute("aria-expanded", open ? "true" : "false");
}

function toggleModuleSource(btn) {
  const moduleName =
    btn.dataset.sourceModule || String(current || "").split("::")[0];
  const mod = moduleByName.get(moduleName);
  if (!mod || !mod.source) return;
  const existing = document.querySelector(
    "#content .sourcebox[data-module-source]",
  );
  if (existing) {
    existing.remove();
    setSourceButtonState(btn, false);
    if (current === `${mod.name}::${SOURCE_SYMBOL_ID}`) {
      current = mod.name;
      renderNav();
      setPageTitle(mod.name);
      writeRoute(routeHash(mod.name));
    }
    return;
  }
  const toolbar = btn.closest(".module-toolbar");
  if (!toolbar) return;
  toolbar.insertAdjacentHTML("afterend", cleanHTML(sourceBox(mod)));
  setSourceButtonState(btn, true);
  const box = $(SOURCE_SYMBOL_ID);
  if (box) box.scrollIntoView({ behavior: "smooth", block: "start" });
}

function toggleInternalSymbols(btn) {
  const moduleName =
    btn.dataset.internalModule || String(current || "").split("::")[0];
  const mod = moduleByName.get(moduleName);
  if (!mod) return;
  const next = !showInternalSymbols;
  setInternalSymbolsVisible(next);
  let selected = null;
  if (current && current.startsWith(`${mod.name}::`)) {
    const currentId = current.split("::").slice(1).join("::");
    const sym = selectedSymbol(mod, currentId);
    if (next || (sym && !isInternalSymbol(sym))) selected = currentId;
  }
  selectModule(mod.name, selected);
}

function moduleToolbar(mod, codeCount, sourceOpen = false, internalCount = 0) {
  const sourceAction = mod.source
    ? `<button data-source-module="${esc(mod.name)}" aria-expanded="${sourceOpen ? "true" : "false"}">${icon("file_code", "ico ico-xs")}<span>${sourceOpen ? "HIDE SOURCE" : "SHOW SOURCE"}</span></button>`
    : "";
  const internalAction =
    internalCount > 0
      ? `<button data-internal-toggle data-internal-module="${esc(mod.name)}" aria-pressed="${showInternalSymbols ? "true" : "false"}">${icon(showInternalSymbols ? "lock" : "dots", "ico ico-xs")}<span>${showInternalSymbols ? "HIDE INTERNALS" : `SHOW INTERNALS (${internalCount})`}</span></button>`
      : "";
  return `<div class="module-toolbar"><div><span>${esc(mod.orig_file || "")}</span></div><div class="module-actions"><button data-route-copy="${esc(routeHash(mod.name))}">${icon("route", "ico ico-xs")}<span>COPY ROUTE</span></button>${internalAction}${sourceAction}${codeCount > 0 ? `<button data-code-action="expand">${icon("code", "ico ico-xs")}<span>EXPAND CODE</span></button><button data-code-action="collapse">${icon("chevron", "ico ico-xs")}<span>COLLAPSE CODE</span></button>` : ""}</div></div>`;
}

function highlightNytrixCode(code) {
  if (!code) return "";
  return highlight(code);
}

function highlightAllCodeBlocks(selector) {
  document.querySelectorAll(`${selector} pre`).forEach((pre) => {
    const codeEl = pre.querySelector("code");
    const raw = normalizeCodeBlock(
      codeEl ? codeEl.textContent : pre.textContent,
    );
    if (!raw.trim()) return;
    const className =
      ((codeEl ? codeEl.className : "") || "") + " " + (pre.className || "");
    const isNy =
      className.includes("language-ny") ||
      className.includes("language-nytrix");
    const hasLanguage = className.includes("language-");
    if (hasLanguage && !isNy && typeof window.hljs !== "undefined" && codeEl) {
      codeEl.textContent = raw;
      window.hljs.highlightElement(codeEl);
      return;
    }
    const html = highlightNytrixCode(raw);
    if (codeEl) codeEl.innerHTML = html;
    else pre.innerHTML = `<code>${html}</code>`;
  });
}

function highlightExampleBlocks(selector) {
  document
    .querySelectorAll(`${selector} .example, ${selector} .smallexample`)
    .forEach((block) => {
      if (block.querySelector("code")) return;
      const raw = normalizeCodeBlock(block.textContent);
      if (!raw.trim()) return;
      const html = highlightNytrixCode(raw);
      block.innerHTML = `<code>${html}</code>`;
    });
}

function highlightInlineCode(selector) {
  document.querySelectorAll(`${selector} code`).forEach((codeEl) => {
    if (codeEl.closest("pre")) return;
    if (
      codeEl.querySelector(".syn-kw, .syn-str, .syn-num, .syn-call, .syn-com")
    )
      return;
    const raw = codeEl.textContent;
    if (!raw.trim()) return;
    if (!codeEl.classList.contains("code")) codeEl.classList.add("code");
    codeEl.innerHTML = highlightNytrixCode(raw);
  });
}

function findAnchor(anchor) {
  const id = String(anchor ?? "").trim();
  if (!id) return null;
  const byId = document.getElementById(id);
  if (byId) return byId;
  return (
    Array.from(document.querySelectorAll("[name]")).find(
      (el) => el.getAttribute("name") === id,
    ) || null
  );
}

function scrollToAnchor(anchor) {
  setTimeout(() => {
    const target = findAnchor(anchor);
    if (!target) return;
    for (let parent = target.parentElement; parent; parent = parent.parentElement) {
      if (parent.tagName === "DETAILS") parent.open = true;
    }
    target.scrollIntoView({ behavior: "smooth", block: "start" });
  }, 60);
}

function hasActiveContentSelection() {
  const selection = window.getSelection ? window.getSelection() : null;
  if (!selection || selection.isCollapsed || selection.rangeCount === 0)
    return false;
  const content = $("content");
  if (!content) return true;
  const range = selection.getRangeAt(0);
  const start = range.startContainer;
  const end = range.endContainer;
  return content.contains(start) || content.contains(end);
}

function visibleMarkdownDocs() {
  return markdownDocsCache.filter(
    (doc) => doc && doc.name !== "NY" && doc.name !== "NYTRIX",
  );
}

function adjacentMarkdownDoc(name, offset) {
  const docs = visibleMarkdownDocs();
  const index = docs.findIndex((doc) => doc.name === name);
  if (index === -1) return null;
  return docs[index + offset] || null;
}

function renderDocPagerLink(doc, direction) {
  if (!doc) return "";
  const isNext = direction === "next";
  const label = isNext ? "Next" : "Previous";
  const chevron = icon("chevron", "ico ico-xs doc-pager-chevron");
  return `<a class="doc-pager-link ${direction}" href="${routeHash(doc.name)}" data-select-module="${esc(doc.name)}"><span class="doc-pager-kicker">${isNext ? "" : chevron}<span>${label}</span>${isNext ? chevron : ""}</span><span class="doc-pager-title">${esc(markdownDocLabel(doc))}</span><span class="doc-pager-route">${esc(doc.name)}</span></a>`;
}

function renderDocPager(docName) {
  const prev = adjacentMarkdownDoc(docName, -1);
  const next = adjacentMarkdownDoc(docName, 1);
  if (!prev && !next) return "";
  return `<nav class="doc-pager" aria-label="Manual page navigation">${renderDocPagerLink(prev, "prev")}${renderDocPagerLink(next, "next")}</nav>`;
}

function buildDocOutlines() {
  const used = new Set();
  document.querySelectorAll(".md-section").forEach((section) => {
    section
      .querySelectorAll(".doc-outline")
      .forEach((outline) => outline.remove());
    const body = section.querySelector(".markdown-content, .html-content");
    if (!body) return;
    const headings = Array.from(body.querySelectorAll("h1, h2, h3, h4")).filter(
      (h) => h.textContent.trim(),
    );
    if (headings.length < 2) return;
    // Collapsed logs hold hundreds of entry headings. Give every heading a
    // stable anchor for in-page links, but list only the page's own sections
    // in the contents dropdown.
    const outlineHeadings = headings.filter((h) => !h.closest("details"));
    const levels = outlineHeadings.map((h) => Number(h.tagName.slice(1)));
    const minLevel = levels.length ? Math.min(...levels) : 1;
    const links = headings
      .map((h) => {
        const base = h.id ? h.id.trim() : slugifyHeading(h.textContent);
        let id = base || "section";
        let n = 2;
        while (used.has(id)) id = `${base}-${n++}`;
        h.id = id;
        used.add(id);
        if (h.closest("details")) return "";
        const level = Math.min(
          Math.max(Number(h.tagName.slice(1)) - minLevel, 0),
          4,
        );
        return `<a class="doc-outline-link lvl-${level}" href="#${encodeURIComponent(id)}">${esc(h.textContent.trim())}</a>`;
      })
      .filter(Boolean)
      .join("");
    if (!links) return;
    const outline = document.createElement("div");
    outline.className = "doc-outline";
    outline.innerHTML = `<div class="doc-outline-title">CONTENTS</div>${links}`;
    section.prepend(outline);
  });
}

function renderOverviewPage(overviewMod, specificDocName = null) {
  if (!specificDocName) {
    renderDocsHome(overviewMod);
    return;
  }
  const selectedDoc = specificDocName
    ? overviewMod.markdown_docs.find((d) => d.name === specificDocName)
    : null;
  const title = selectedDoc
    ? markdownDocLabel(selectedDoc)
    : specificDocName || overviewMod.name;
  setPageTitle(title);
  let html = header(
    title,
    selectedDoc ? markdownDocSummary(selectedDoc) : overviewMod.module_doc,
    "",
    docIconName(specificDocName),
  );
  const docsToRender = specificDocName
    ? overviewMod.markdown_docs.filter((d) => d.name === specificDocName && !isOverviewDoc(d))
    : overviewMod.markdown_docs.filter(
        (d) => d.name !== "NY" && d.name !== "NYTRIX" && !isOverviewDoc(d),
      );
  docsToRender.forEach((doc) => {
    const body =
      doc.format === "html" ? DOMPurify.sanitize(doc.html) : markdownHtml(doc.html);
    const cls = doc.format === "html" ? "html-content" : "markdown-content";
    html += `<div class="md-section" id="md-${esc(doc.name)}" data-doc-route="${esc(doc.name)}"><div class="${cls}">${body}</div></div>`;
  });
  if (specificDocName) html += renderDocPager(specificDocName);
  setHTML("content", html);
  rewriteMarkdownDocLinks();
  highlightAllCodeBlocks(".markdown-content");
  highlightAllCodeBlocks(".html-content");
  highlightExampleBlocks(".html-content");
  highlightInlineCode(".markdown-content");
  highlightInlineCode(".html-content");
  buildDocOutlines();
  const examples = document.querySelector('[data-doc-route="learn/rendering"] #playable-examples');
  if (examples) {
    examples.insertAdjacentHTML("afterend", renderGames());
    for (const button of examples.nextElementSibling.querySelectorAll("[data-game]"))
      button.onclick = () => playGame(button);
  }
  enhanceRenderSlideshows();
  if (window.MathJax && window.MathJax.typesetPromise)
    window.MathJax.typesetPromise();
}

function formatVideoTime(seconds) {
  const value = Number.isFinite(seconds) ? Math.max(0, Math.floor(seconds)) : 0;
  return Math.floor(value / 60) + ":" + String(value % 60).padStart(2, "0");
}

function toggleVideo(video) {
  if (!video) return;
  if (video.paused) video.play().catch(() => {});
  else video.pause();
}

function visibleVideo() {
  const videos = [...document.querySelectorAll(".slideshow-stage video, .tour-media video")];
  const height = window.innerHeight || document.documentElement.clientHeight || 0;
  return videos.find((video) => {
    const rect = video.getBoundingClientRect();
    if (rect.width < 2 || rect.height < 2) return false;
    const style = getComputedStyle(video);
    return style.display !== "none" && style.visibility !== "hidden" && rect.bottom > 0 && rect.top < height;
  }) || null;
}

function createVideoControls(video, chapters = []) {
  const bar = document.createElement("div");
  bar.className = "video-controls";
  bar.innerHTML = `<button type="button" class="vc-play" aria-label="Play">▶ Play</button>
    <div class="vc-track">
      <input class="vc-seek" type="range" min="0" max="1000" value="0" step="1" aria-label="Seek video">
      <div class="vc-marks"></div>
    </div>
    <span class="vc-time">0:00 / 0:00</span>
    <button type="button" class="vc-mute" aria-label="Unmute">Muted</button>
    <button type="button" class="vc-full" aria-label="Fullscreen">Full</button>`;
  const play = bar.querySelector(".vc-play");
  const seek = bar.querySelector(".vc-seek");
  const time = bar.querySelector(".vc-time");
  const mute = bar.querySelector(".vc-mute");
  const full = bar.querySelector(".vc-full");
  let pointer = null;
  const markWrap = bar.querySelector(".vc-marks");
  // Keep the label outside the clipped control bar and its chamfered buttons.
  const label = document.createElement("output");
  label.className = "vc-shot";
  label.hidden = true;
  label.setAttribute("aria-live", "off");
  markWrap.setAttribute("role", "group");
  markWrap.setAttribute("aria-label", "Film shots");
  bar.prepend(markWrap);
  const showShot = (chapter, mark) => {
    const host = bar.parentElement;
    if (!host) return;
    if (label.parentElement !== host) host.append(label);
    label.textContent = chapter.id + "  ·  " + chapter.label + "  /  " + chapter.stamp;
    label.hidden = false;
    const rect = mark.getBoundingClientRect();
    const bounds = host.getBoundingClientRect();
    const half = label.offsetWidth / 2;
    const x = rect.left - bounds.left + rect.width / 2;
    label.style.left = Math.max(half + 6, Math.min(bounds.width - half - 6, x)) + "px";
    const anchor = host.querySelector(".slideshow-bar") || mark;
    label.style.top = (anchor.getBoundingClientRect().top - bounds.top - 9) + "px";
  };
  const hideShot = () => { label.hidden = true; };
  // Touch has no pointer leave after tapping a marker. Retire the hint
  // on the seek so it cannot cover the picture or name the previous shot.
  video.addEventListener("seeking", hideShot);
  video.addEventListener("play", hideShot);
  function setShots(shots) {
    chapters = shots;
    hideShot();
    markWrap.hidden = shots.length < 2;
    markWrap.replaceChildren(...shots.map(chapter => {
      const mark = document.createElement("button");
      mark.type = "button";
      mark.className = "vc-mark";
      mark.setAttribute("aria-label", chapter.id + " " + chapter.label + ", " + chapter.stamp);
      mark.onpointerenter = mark.onfocus = () => showShot(chapter, mark);
      mark.onpointerleave = mark.onblur = hideShot;
      mark.onclick = () => {
        if (!Number.isFinite(video.duration)) return;
        // Paused chapters otherwise show the black frame at a fade-in.
        const preview = video.paused ? (chapter.preview || 0) : 0;
        video.currentTime = Math.min(video.duration, chapter.time + preview);
        hideShot();
        syncTime();
      };
      return mark;
    }));
  }
  bar.setShots = setShots;
  setShots(chapters);
  bar.jumpChapter = (direction) => {
    if (!chapters.length || !Number.isFinite(video.duration)) return;
    const now = video.currentTime;
    const currentIndex = chapters.findLastIndex(c => now + 0.05 >= c.time);
    let nextIndex;
    if (direction > 0) nextIndex = Math.min(chapters.length - 1, currentIndex + 1);
    else nextIndex = currentIndex < 0 ? 0 : Math.max(0, currentIndex - 1);
    const chapter = chapters[nextIndex];
    const preview = video.paused ? (chapter.preview || 0) : 0;
    video.currentTime = Math.min(video.duration, chapter.time + preview);
    syncTime();
    const mark = markWrap.children[nextIndex];
    if (mark) showShot(chapter, mark);
  };
  const syncPlay = () => {
    play.textContent = video.paused ? "▶ Play" : "❚❚ Pause";
    play.setAttribute("aria-label", video.paused ? "Play" : "Pause");
  };
  const syncMute = () => {
    mute.textContent = video.muted ? "Muted" : "Sound";
    mute.setAttribute("aria-label", video.muted ? "Unmute" : "Mute");
  };
  const syncTime = () => {
    const duration = Number.isFinite(video.duration) ? video.duration : 0;
    if (pointer === null) {
      seek.value = duration ? String(Math.round((video.currentTime / duration) * 1000)) : "0";
    }
    seek.style.setProperty("--seek-p", (duration ? Math.min(1, Math.max(0, video.currentTime / duration)) * 100 : 0).toFixed(2) + "%");
    const index = chapters.findLastIndex(c => video.currentTime + 0.001 >= c.time);
    if (index >= 0) {
      const current = markWrap.children[index];
      if (!current.hasAttribute("aria-current")) {
        markWrap.querySelector("[aria-current]")?.removeAttribute("aria-current");
        current.setAttribute("aria-current", "true");
      }
    }
    seek.setAttribute("aria-valuetext", formatVideoTime(video.currentTime) + " of " + formatVideoTime(duration));
    time.textContent = formatVideoTime(video.currentTime) + " / " + formatVideoTime(duration);
  };

  // Clicking the picture stops or resumes the presentation; the controls
  // stay separate so seeking and fullscreen do not toggle playback.
  if (!video.dataset.clickToggle) {
    video.dataset.clickToggle = "1";
    video.addEventListener("click", () => toggleVideo(video));
  }
  play.onclick = () => toggleVideo(video);
  // Capture beyond the ends of the rail, including touch and pen. Keep
  // playback state intact and leave native range keys to the browser.
  function scrub(event) {
    const rect = seek.getBoundingClientRect();
    if (!rect.width || !Number.isFinite(video.duration)) return;
    const fraction = Math.max(0, Math.min(1, (event.clientX - rect.left) / rect.width));
    seek.value = String(Math.round(fraction * 1000));
    video.currentTime = fraction * video.duration;
    syncTime();
  }
  seek.addEventListener("pointerdown", event => {
    if (!event.isPrimary || event.button !== 0 || !Number.isFinite(video.duration)) return;
    event.preventDefault();
    pointer = event.pointerId;
    seek.setPointerCapture(pointer);
    seek.focus({ preventScroll: true });
    scrub(event);
  });
  seek.addEventListener("pointermove", event => {
    if (event.pointerId === pointer) scrub(event);
  });
  function release(event) {
    if (event.pointerId !== pointer) return;
    if (event.type === "pointerup") scrub(event);
    pointer = null;
    syncTime();
  }
  for (const event of ["pointerup", "pointercancel", "lostpointercapture"])
    seek.addEventListener(event, release);
  seek.addEventListener("input", () => {
    if (pointer === null && Number.isFinite(video.duration)) {
      video.currentTime = (Number(seek.value) / 1000) * video.duration;
      syncTime();
    }
  });
  mute.onclick = () => {
    video.muted = !video.muted;
    syncMute();
  };
  full.onclick = () => {
    if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
    else (video.parentElement || video).requestFullscreen?.().catch(() => {});
  };
  for (const event of ["play", "pause", "ended", "loadedmetadata", "durationchange", "timeupdate", "seeked"])
    video.addEventListener(event, event === "play" || event === "pause" ? syncPlay : syncTime);
  video.addEventListener("volumechange", syncMute);
  syncPlay();
  syncMute();
  syncTime();
  return bar;
}

// Frame numbers in the 30 fps master. The gallery keeps these same IDs.
const TOUR_CHAPTERS = [
  [0, "Nytrix", 2.3],
  [120, "From waves to curves", 5.4],
  [1290, "Modular systems", 5.5],
  [1590, "A rich standard library", 5.5],
].map(([frame, label, preview = 0], index) => {
  const time = frame / 30;
  const stamp = formatVideoTime(time) + (frame % 30 ? "." + String(Math.round(frame % 30 * 100 / 30)).padStart(2, "0") : "");
  return { time, label, stamp, preview, id: String(index + 1).padStart(2, "0") };
});

let tourScrollFrame = 0;
function syncTourScroll() {
  tourScrollFrame = 0;
  const section = document.querySelector(".engine-tour");
  const video = section?.querySelector(".tour-media video") ||
    document.querySelector(".slideshow-stage video");
  const bounds = video?.getBoundingClientRect();
  const top = Math.max(0, $("content-area")?.getBoundingClientRect().top ?? 0);
  // Hide throughout the opening film. In articles keep search available
  // until the inline player actually enters the viewport.
  const playingArea = bounds && bounds.bottom > top && (section || bounds.top < window.innerHeight);
  document.body.classList.toggle("tour-past", !playingArea);
}
function setupTourScroll() {
  syncTourScroll();
  const main = document.getElementById("content-area") || document.querySelector("main");
  const target = main || document.scrollingElement || document.documentElement;
  if (target.dataset.tourScroll) return;
  target.dataset.tourScroll = "1";
  // The pane scrolls on desktop. Narrow layouts may scroll the document.
  const schedule = () => {
    if (!tourScrollFrame) tourScrollFrame = requestAnimationFrame(syncTourScroll);
  };
  target.addEventListener("scroll", schedule, { passive: true });
  window.addEventListener("scroll", schedule, { passive: true });
  window.addEventListener("resize", syncTourScroll, { passive: true });
}

// Burned-in titles scale with the frame. Repeat the active beat in
// selectable text under the picture on small screens.
const TOUR_BEATS = [
  [0, "Nytrix", "A language for native software."],
  [4, "Two waves", "One function samples two sine waves.", 2.4],
  [7.6, "Static typing", "Catch type errors before your program runs.", 1.8],
  [10.8, "From waves to points", "Pair the two signals to get a position.", 2.6],
  [14, "One rule, 512 points", "Apply the function to a range with map.", 2.5],
  [18.1, "Compute at build time", "The program starts with the curve already in memory.", 2],
  [22, "A curve in space", "Each call returns a point in space.", 4.7],
  [28, "A surface", "Join rings along the curve.", 2.8],
  [33, "Direction", "Colour shows which way it faces.", 1],
  [38, "Light", "Draw the knot in one call.", 1],
  [43, "Modular systems", "Combine modules to fit the task.", 1.6],
  [46.55, "Shared code", "Reuse the same terrain in the editor.", 1.95],
  [49.9, "Studio", "Studio opens the same terrain data.", 1.5],
  [53, "A rich standard library", "The core libraries are written in Nytrix."],
];

// The source link follows the example even when the viewer scrubs backwards.
const TOUR_SOURCES = [
  [0, "signals.ny"], [22, "knot.ny"], [28, "frame.ny"],
  [43, "terrain.ny"], [53, "stack.ny"],
];

function setupTourVideo() {
  document.querySelectorAll(".tour-media video").forEach((video) => {
    if (video.dataset.controls) return;
    video.dataset.controls = "1";
    // Source-only checkouts can build the manual without a local film.
    // Keep navigation and search usable if no playable file is available.
    const unavailable = () => {
      video.closest(".engine-tour")?.remove();
      syncTourScroll();
    };
    handleFilmErrors(video, unavailable);
    if (!video.isConnected) return;
    const bar = createVideoControls(video, TOUR_CHAPTERS);
    const caption = document.createElement("div");
    caption.className = "tour-caption";
    const title = document.createElement("strong");
    const detail = document.createElement("span");
    caption.append(title, detail);
    video.after(caption);
    const media = video.closest(".tour-media");
    const source = media?.querySelector(".tour-source");
    const syncCaption = () => {
      const current = Math.round(video.duration * 30) === 1830;
      const file = TOUR_SOURCES.findLast(([at]) => video.currentTime >= at)?.[1];
      if (source && file && source.dataset.file !== file) {
        source.dataset.file = file;
        source.href = "assets/website/rendering/source/" + file + ".txt";
        source.setAttribute("aria-label", "Read " + file);
      }
      const beat = current && TOUR_BEATS.findLast(([start]) => video.currentTime >= start);
      caption.hidden = !beat;
      if (!beat || title.textContent === beat[1]) return;
      title.textContent = beat[1];
      detail.textContent = beat[2];
    };
    for (const event of ["loadedmetadata", "timeupdate", "seeking"])
      video.addEventListener(event, syncCaption);
    syncCaption();
    // The film is silent.
    bar.querySelector(".vc-mute").hidden = true;
    if (source) bar.append(source);
    video.after(bar);
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) {
      video.autoplay = false;
      video.pause();
    } else video.play().catch(() => {});
  });
  setupTourScroll();
}

function enhanceRenderSlideshows() {
  document.querySelectorAll(".render-slideshow[data-video]").forEach((gallery) => {
    if (gallery.dataset.ready) return;
    const figures = [...gallery.querySelectorAll("figure[data-start]")];
    if (!figures.length) return;
    const asset = path => (path || "").replace(/^\.\.\/\.\.\/assets\/website\//, "assets/website/");
    const clips = figures.map((fig) => ({
      src: filmSource(asset(fig.dataset.clip || gallery.dataset.video)),
      start: Number(fig.dataset.start || 0),
      end: Number(fig.dataset.end || 0),
      title: fig.querySelector("b")?.textContent || "",
      text: fig.querySelector("span")?.textContent || "",
      poster: asset(fig.querySelector("img")?.getAttribute("src")),
      href: fig.querySelector("a")?.getAttribute("href") || gallery.dataset.video,
    }));
    const reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    let index = 0;
    const stage = document.createElement("div");
    stage.className = "slideshow-stage";
    const video = document.createElement("video");
    video.muted = true;
    video.playsInline = true;
    video.preload = "metadata";
    video.poster = clips[0].poster;
    const bar = document.createElement("div");
    bar.className = "slideshow-bar";
    bar.innerHTML = `<div class="slideshow-copy"><b></b><span></span></div>
      <div class="slideshow-nav">
        <button type="button" data-step="-1" aria-label="Previous clip">‹</button>
        <button type="button" data-step="1" aria-label="Next clip">›</button>
      </div>`;
    const controls = createVideoControls(video);
    controls.querySelector(".vc-mute").hidden = true;
    const tabs = document.createElement("ol");
    tabs.className = "slideshow-tabs";
    tabs.setAttribute("aria-label", "Film clips");
    clips.forEach((clip, i) => {
      const item = document.createElement("li");
      const button = document.createElement("button");
      button.type = "button";
      button.innerHTML = `<img src="${esc(clip.poster)}" alt=""><span>${esc(clip.title)}</span>
        <small>${formatVideoTime(clip.end - clip.start)}</small>`;
      button.onclick = () => {
        show(i, true);
        // A tab can be visible while the picture sits behind the header.
        const bounds = stage.getBoundingClientRect();
        if (bounds.top < 56 || bounds.bottom > window.innerHeight)
          stage.scrollIntoView({ block: "start", behavior: "instant" });
      };
      item.append(button);
      tabs.append(item);
    });
    stage.append(video, controls, bar);
    gallery.replaceChildren(stage, tabs);
    gallery.classList.add("is-live");
    gallery.dataset.ready = "1";
    const title = bar.querySelector(".slideshow-copy b");
    const text = bar.querySelector(".slideshow-copy span");
    let beats = [];
    function syncBeat() {
      const clip = clips[index];
      const at = clip.start + video.currentTime;
      const beat = beats.findLast(([start]) => at + 0.001 >= start);
      if (!beat || title.textContent === beat[1]) return;
      title.textContent = beat[1];
      text.textContent = beat[2];
    }
    for (const event of ["loadedmetadata", "timeupdate", "seeking"])
      video.addEventListener(event, syncBeat);
    function show(next, play) {
      index = (next + clips.length) % clips.length;
      const clip = clips[index];
      // Each clip has its own clock. Jump to the action in the open
      // file without reloading it or starting a second player.
      beats = TOUR_BEATS.filter(([at]) => at >= clip.start && at < clip.end);
      controls.setShots(beats.map(([at, label, , hold], i) => {
        const time = at - clip.start;
        // A paused shot should land on its own art, even when the chapter
        // thumbnail comes from a later pass of the same camera move.
        const preview = hold ?? (i === 0 ? (TOUR_CHAPTERS[index]?.preview || 0) : 0);
        return { time, label, preview, stamp: formatVideoTime(time), id: String(i + 1).padStart(2, "0") };
      }));
      video.setAttribute("aria-label", clip.title);
      title.textContent = clip.title;
      text.textContent = clip.text;
      [...tabs.querySelectorAll("button")].forEach((button, i) =>
        button.setAttribute("aria-current", String(i === index)),
      );
      video.pause();
      if (video.dataset.clip !== clip.src) {
        video.dataset.clip = clip.src;
        video.poster = clip.poster;
        video.src = clip.src;
        video.load();
      }
      syncBeat();
      if (play) video.play().catch(() => {});
    }
    // Each tab loads a separate file. Arrow keys should change files too.
    controls.jumpChapter = direction => show(index + direction, !video.paused);
    video.addEventListener("loadedmetadata", () => {
      if (Number.isFinite(video.duration)) {
        tabs.children[index].querySelector("small").textContent = formatVideoTime(video.duration);
      }
    });
    handleFilmErrors(video, () => {
      // Preserve the text of each chapter even in a manual-only build.
      const list = document.createElement("ol");
      for (const clip of clips) {
        const item = document.createElement("li");
        item.textContent = clip.title + " — " + clip.text;
        list.append(item);
      }
      gallery.replaceWith(list);
      syncTourScroll();
    });
    video.addEventListener("ended", () => { if (!reduced) show(index + 1, true); });
    bar.querySelectorAll("[data-step]").forEach((button) => {
      button.onclick = () => show(index + Number(button.dataset.step), true);
    });
    show(0, !reduced);
    syncTourScroll();
  });
}

function renderModuleContent(mod, selectedId = null) {
  const allSyms = mod._sortedSymbols || [];
  const internalCount = moduleInternalSymbolCount(mod);
  const syms = moduleVisibleSymbols(mod);
  const sourceSelected = selectedId === SOURCE_SYMBOL_ID;
  const stats = allSyms.length
    ? internalCount
      ? showInternalSymbols
        ? `${allSyms.length} symbols · ${internalCount} internal shown`
        : `${syms.length} public symbols · ${internalCount} internal hidden`
      : `${allSyms.length} symbols`
    : "Namespace";
  let html = header(mod.name, moduleDocSummary(mod), stats, moduleIconName(mod.name));
  html += renderModuleDoc(mod);
  if (allSyms.length || mod.source)
    html += moduleToolbar(
      mod,
      syms.filter((s) => s.code).length,
      sourceSelected,
      internalCount,
    );
  if (mod.source && sourceSelected) html += sourceBox(mod);
  if (!syms.length)
    return (
      html +
      (allSyms.length
        ? `<div class="empty">Internal symbols are hidden.</div>`
        : "")
    );
  html += `<div class="grid">`;
  syms.forEach((s) => {
    const arg = getArgs(s.sig);
    const internal = isInternalSymbol(s);
    html += `<div class="card symbol-card ${internal ? "internal-symbol" : ""}" id="${esc(s.id)}" data-select-module="${esc(mod.name)}" data-select-symbol="${esc(s.id)}"><div class="row"><div class="name">${icon(s.kind === "function" ? "code" : "box", "ico api-card-ico")}<span class="syn-module">${esc(mod.name)}</span> <span class="syn-call">${esc(s.name)}</span>${arg ? `(${esc(arg)})` : ""}</div><div class="kind">${esc(internal ? `internal ${s.kind}` : s.kind)}</div></div><div class="card-body"><div class="doc-label">DOCUMENTATION</div><div class="doc">${renderRichDocstring(s.doc)}</div>${renderImports(s.imports)}${s.code ? codeBox(s.code) : ""}</div></div>`;
  });
  html += `</div>`;
  return html;
}

function renderModule(name, selectedId = null) {
  const mod = moduleByName.get(name);
  if (!mod) return;
  setPageTitle(
    selectedId === SOURCE_SYMBOL_ID ? `${mod.name} Source` : mod.name,
  );
  setHTML("content", renderModuleContent(mod, selectedId));
  if (window.MathJax && window.MathJax.typesetPromise)
    window.MathJax.typesetPromise();
}

function renderCategoryOverview(categoryPath) {
  setPageTitle(categoryPath);
  const categoryModules = (
    categoryModulesByPath.get(categoryPath) || []
  ).slice();
  if (categoryModules.length === 0) {
    setHTML(
      "content",
      header(categoryPath, "Namespace", "No entries", moduleIconName(categoryPath)) +
        `<div class="empty">No modules found.</div>`,
    );
    return;
  }
  categoryModules.sort((a, b) => a.name.localeCompare(b.name));
  const prefix = categoryPath + ".";
  const childGroups = new Map();
  const directModules = [];
  categoryModules.forEach((mod) => {
    if (mod.name === categoryPath) return;
    const rest = mod.name.slice(prefix.length);
    const parts = rest.split(".");
    if (parts.length > 1) {
      const groupPath = prefix + parts[0];
      if (!childGroups.has(groupPath)) childGroups.set(groupPath, []);
      childGroups.get(groupPath).push(mod);
    } else directModules.push(mod);
  });
  const groupPaths = new Set(childGroups.keys());
  const visibleDirect = directModules.filter(
    (mod) => !groupPaths.has(mod.name),
  );
  const categoryModule = moduleByName.get(categoryPath);
  const categorySummary =
    API_NAMESPACE_SUMMARIES.get(categoryPath) ||
    (categoryModule
      ? moduleDocSummary(categoryModule)
      : `Open entries under ${categoryPath}.`);
  let html = header(
    categoryPath,
    categorySummary,
    "Namespace",
    moduleIconName(categoryPath),
  );
  if (categoryModule) html += renderModuleDoc(categoryModule);
  if (childGroups.size) {
    html += `<section class="api-section"><div class="docs-section-head"><div><h2>Namespaces</h2><p>Open a child namespace.</p></div><span>Namespace</span></div><div class="api-card-grid">`;
    Array.from(childGroups.entries())
      .sort((a, b) => a[0].localeCompare(b[0]))
      .forEach(([path, modules]) => {
        html += renderNamespaceCard(path, modules);
      });
    html += `</div></section>`;
  }
  if (visibleDirect.length) {
    html += `<section class="api-section"><div class="docs-section-head"><div><h2>Modules</h2><p>Direct modules in this namespace.</p></div><span>Module</span></div><div class="api-card-grid">`;
    visibleDirect.forEach((mod) => {
      html += renderModuleCard(mod);
    });
    html += `</div></section>`;
  }
  setHTML("content", html);
  if (window.MathJax && window.MathJax.typesetPromise)
    window.MathJax.typesetPromise();
}

function renderTagPage(tag) {
  setPageTitle(`Tag / ${tag}`);
  const entry = tagEntries.find((e) => e.tag === tag);
  const modules = entry ? entry.modules : [];
  let html = header(
    `Tag / ${tag}`,
    `Entries marked with ${tag}.`,
    "Tag",
    "tag",
  );
  if (!modules.length) {
    setHTML("content", html + `<div class="empty">No modules found.</div>`);
    return;
  }
  html += `<div class="tag-page-bar"><a href="${routeHash("tags")}" onclick="selectTagIndex();event.preventDefault();">${icon("list", "ico ico-xs")}<span>All tags</span></a><span>Matches</span></div>`;
  html += `<div class="tag-module-grid">`;
  modules.forEach((m) => {
    const summary = moduleDocSummary(m);
    const tagList = m.tags || [];
    const tags = tagList
      .slice(0, 8)
      .map((t) => `<code>${esc(t)}</code>`)
      .join("");
    const more =
      tagList.length > 8 ? `<code>+${tagList.length - 8}</code>` : "";
    html += `<a class="tag-module-card" href="${routeHash(m.name)}" data-select-module="${esc(m.name)}"><span class="tag-module-name">${icon(moduleIconName(m.name), "ico api-card-ico")}<span>${highlightModuleLabel(m.name)}</span></span><p>${esc(summary)}</p><div class="tag-card-tags">${tags}${more}</div></a>`;
  });
  setHTML("content", html + `</div>`);
}

function renderTagIndexPage() {
  setPageTitle("Tags");
  const entries = tagEntriesByWeight();
  let html = header(
    "Tags",
    "Keyword index for API namespaces.",
    "Index",
    "tag",
  );
  if (!entries.length) {
    setHTML("content", html + `<div class="empty">No tags found.</div>`);
    return;
  }
  html += `<div class="tag-index-grid">`;
  entries.forEach((entry) => {
    const preview = entry.modules
      .slice(0, 3)
      .map((m) => m.name)
      .join(" · ");
    html += `<a class="tag-index-card" href="${routeHash("tag", entry.tag)}" data-select-tag="${esc(entry.tag)}"><div class="tag-index-name">${icon("tag", "ico ico-xs")}<span>${esc(entry.tag)}</span></div><div class="tag-index-meta">Tag</div>${preview ? `<p>${esc(preview)}</p>` : ""}</a>`;
  });
  setHTML("content", html + `</div>`);
}

function selectTagIndex(options = {}) {
  current = "Tags";
  renderTagIndexPage();
  renderNav();
  writeRoute(routeHash("tags"), options);
  $("content-area").scrollTo(0, 0);
  const asideElement = $("aside");
  if (
    !isDesktopNav() &&
    asideElement &&
    asideElement.classList.contains("active")
  )
    toggleSidebar();
}

function selectTag(tag, options = {}) {
  tag = normalizeTag(tag);
  current = `tag::${tag}`;
  renderTagPage(tag);
  renderNav();
  writeRoute(routeHash("tag", tag), options);
  $("content-area").scrollTo(0, 0);
  const asideElement = $("aside");
  if (
    !isDesktopNav() &&
    asideElement &&
    asideElement.classList.contains("active")
  )
    toggleSidebar();
}

function selectModule(name, symbolNameOrId = null, options = {}) {
  options = options || {};
  if (!symbolNameOrId && name.includes("::")) {
    const parts = name.split("::");
    name = parts[0].trim();
    symbolNameOrId = parts.slice(1).join("::").trim();
  }
  const safeName = resolveRouteName(name);
  if (!safeName) {
    name = "Overview";
    symbolNameOrId = null;
  } else {
    name = safeName;
    symbolNameOrId = resolveRouteSymbol(name, symbolNameOrId);
  }
  current = name;
  let actualId = symbolNameOrId;

  const overviewMod = moduleByName.get("Overview");
  const markdownDoc = markdownDocByName.get(name);
  const isMarkdown = Boolean(markdownDoc);
  const isModule = moduleByName.has(name);
  const hasChildren = categorySet.has(name);

  if (name === "Tags") {
    renderTagIndexPage();
  } else if (name === "Overview" || (isMarkdown && isOverviewDoc(markdownDoc))) {
    renderOverviewPage(overviewMod);
  } else if (isMarkdown) {
    renderOverviewPage(overviewMod, name);
  } else if (hasChildren) {
    renderCategoryOverview(name);
  } else if (isModule) {
    const routeMod = moduleByName.get(name);
    const routeSym = selectedSymbol(routeMod, symbolNameOrId);
    if (routeSym && isInternalSymbol(routeSym)) setInternalSymbolsVisible(true);
    renderModule(name, symbolNameOrId);
    if (symbolNameOrId) {
      const mod = moduleByName.get(name);
      const symbol = selectedSymbol(mod, symbolNameOrId);
      if (symbol) {
        actualId = symbol.id;
        current = `${name}::${symbol.id}`;
      } else if (symbolNameOrId === SOURCE_SYMBOL_ID && mod && mod.source) {
        actualId = SOURCE_SYMBOL_ID;
        current = `${name}::${SOURCE_SYMBOL_ID}`;
      }
    }
  }

  renderNav();

  if (options.scrollAnchor || (isMarkdown && symbolNameOrId)) {
    scrollToAnchor(options.scrollAnchor || symbolNameOrId);
  } else if (symbolNameOrId) {
    setTimeout(() => {
      const symbolElement = $(actualId);
      if (symbolElement)
        symbolElement.scrollIntoView({ behavior: "smooth", block: "start" });
    }, 50);
  } else $("content-area").scrollTo(0, 0);

  writeRoute(routeHash(name, actualId), options);

  const asideElement = $("aside");
  if (
    !isDesktopNav() &&
    asideElement &&
    asideElement.classList.contains("active")
  )
    toggleSidebar();
}

function doSearch() {
  const q = $("search").value.trim().toLowerCase();
  if (!q) {
    if (current && current.startsWith("tag::")) selectTag(current.slice(5));
    else if (current === "Tags") selectTagIndex();
    else if (current) selectModule(current);
    else if (data.length) selectModule(data[0].name);
    return;
  }
  setPageTitle("Search");
  const terms = searchTerms(q);
  const scored = [];
  for (const row of searchRows) {
    if (
      row.type === "symbol" &&
      !showInternalSymbols &&
      isInternalSymbol(row.symbol)
    )
      continue;
    const score = searchScore(row, q, terms);
    if (score >= 0) scored.push({ row, score });
  }
  scored.sort((a, b) => {
    if (b.score !== a.score) return b.score - a.score;
    return String(a.row.name || a.row.mod || "").localeCompare(
      String(b.row.name || b.row.mod || ""),
    );
  });
  const hits = scored.slice(0, SEARCH_LIMIT).map((hit) => hit.row);
  let html = header("Search", `Query: ${q}`, `${hits.length} matches`, "search");
  if (!hits.length) {
    setHTML("content", html + `<div class="empty">No matches found.</div>`);
    return;
  }
  html += `<div class="grid">`;
  hits.forEach((row) => {
    if (row.type === "doc") {
      const route = row.doc.name;
      html += `<a class="card search-doc-card" href="${routeHash(route)}" data-select-module="${esc(route)}"><div class="row"><div class="name">${icon(docIconName(route), "ico api-card-ico")}<span class="syn-module">docs</span> <span class="syn-call">${esc(markdownDocLabel(row.doc))}</span></div><div class="kind">doc</div></div><div class="card-body"><div class="doc">${esc(markdownDocSummary(row.doc))}</div></div></a>`;
      return;
    }
    if (row.type === "module") {
      const mod = moduleByName.get(row.mod);
      html += `<div class="card" data-select-module="${esc(row.mod)}"><div class="row"><div class="name">${icon(moduleIconName(row.mod), "ico api-card-ico")}<span class="syn-module">${esc(row.mod)}</span></div><div class="kind">module</div></div><div class="card-body"><div class="doc">${esc(moduleDocSummary(mod))}</div></div></div>`;
      return;
    }
    const s = row.symbol;
    if (!showInternalSymbols && isInternalSymbol(s)) return;
    const arg = getArgs(s.sig);
    const internal = isInternalSymbol(s);
    html += `<div class="card symbol-card ${internal ? "internal-symbol" : ""}" data-select-module="${esc(row.mod)}" data-select-symbol="${esc(s.id)}"><div class="row"><div class="name">${icon(s.kind === "function" ? "code" : "box", "ico api-card-ico")}<span class="syn-module">${esc(row.mod)}</span> <span class="syn-call">${esc(s.name)}</span>${arg ? `(${esc(arg)})` : ""}</div><div class="kind">${esc(internal ? `internal ${s.kind}` : s.kind)}</div></div><div class="card-body"><div class="doc-label">DOCUMENTATION</div><div class="doc">${renderRichDocstring(s.doc)}</div>${renderImports(s.imports)}${s.code ? codeBox(s.code) : ""}</div></div>`;
  });
  setHTML("content", html + `</div>`);
}

function scheduleSearch() {
  clearTimeout(searchTimer);
  searchTimer = setTimeout(doSearch, 90);
}

initDataIndexes();
setupDesktopNav();

const contentEl = $("content");
if (contentEl) {
  contentEl.addEventListener("click", (e) => {
    const codeBtn = e.target.closest("button[data-code-toggle]");
    if (codeBtn) {
      toggleCode(codeBtn);
      e.preventDefault();
      e.stopPropagation();
      return;
    }
    const sourceBtn = e.target.closest("button[data-source-module]");
    if (sourceBtn) {
      toggleModuleSource(sourceBtn);
      e.preventDefault();
      e.stopPropagation();
      return;
    }
    const internalBtn = e.target.closest("button[data-internal-toggle]");
    if (internalBtn) {
      toggleInternalSymbols(internalBtn);
      e.preventDefault();
      e.stopPropagation();
      return;
    }
    const codeAction = e.target.closest("button[data-code-action]");
    if (codeAction) {
      setAllCode(codeAction.dataset.codeAction === "expand");
      e.preventDefault();
      e.stopPropagation();
      return;
    }
    const routeBtn = e.target.closest("button[data-route-copy]");
    if (routeBtn) {
      copyText(routeBtn.dataset.routeCopy || "", routeBtn);
      e.preventDefault();
      e.stopPropagation();
      return;
    }
    const feedCopyBtn = e.target.closest("[data-feed-copy]");
    if (feedCopyBtn) {
      copyText(feedUrl(), feedCopyBtn);
      e.preventDefault();
      e.stopPropagation();
      return;
    }
    const copyBtn = e.target.closest("button.copy[data-copy]");
    if (copyBtn) {
      copyText(copyBtn.dataset.copy || "", copyBtn);
      e.stopPropagation();
      return;
    }
    const copySourceBtn = e.target.closest("button.copy[data-copy-source]");
    if (copySourceBtn) {
      const box = copySourceBtn.closest(".sourcebox");
      const code = box && box.querySelector("pre code");
      copyText(code ? code.textContent : "", copySourceBtn);
      e.preventDefault();
      e.stopPropagation();
      return;
    }
    if (hasActiveContentSelection()) return;
    const docRouteLink = e.target.closest(
      "a[data-doc-route], button[data-doc-route], [role='link'][data-doc-route]",
    );
    if (docRouteLink) {
      const { docRoute, docAnchor } = docRouteLink.dataset;
      selectModule(docRoute || "Overview", markdownDocByName.has(docRoute) ? docAnchor : null, {
        scrollAnchor: docAnchor || null,
      });
      e.preventDefault();
      e.stopPropagation();
      return;
    }
    const localDocAnchor = e.target.closest(
      ".doc-outline-link, .markdown-content a[href^='#'], .html-content a[href^='#']",
    );
    if (localDocAnchor) {
      const anchor =
        localDocAnchor.dataset.docAnchor ||
        decodeRouteHash(
          (localDocAnchor.getAttribute("href") || "").replace(/^#/, ""),
        );
      scrollToAnchor(anchor);
      e.preventDefault();
      e.stopPropagation();
      return;
    }
    const tagLink = e.target.closest("[data-select-tag]");
    if (tagLink) {
      selectTag(tagLink.dataset.selectTag || "");
      e.preventDefault();
      e.stopPropagation();
      return;
    }
    if (e.target.closest(".codebox")) {
      e.stopPropagation();
      return;
    }
    const card = e.target.closest("[data-select-module]");
    if (card) {
      selectModule(
        card.dataset.selectModule || "Overview",
        card.dataset.selectSymbol || null,
      );
      e.preventDefault();
    }
  });
}

function routeFromHash() {
  const h = decodeRouteHash(window.location.hash.slice(1));
  if (!h) {
    selectModule("Overview", null, { preserveHash: true });
    return;
  }
  if (h.trim() === "play") {
    selectModule("learn/rendering", null, { preserveHash: true, scrollAnchor: "playable-examples" });
    return;
  }
  if (h.trim() === "tags" || h.trim() === "Tags") {
    selectTagIndex({ preserveHash: true });
    return;
  }
  const parts = h.split("::");
  if (parts.length > 1 && parts[0] === "tag") {
    selectTag(parts.slice(1).join("::").trim(), { preserveHash: true });
    return;
  }
  if (parts.length > 1 && resolveRouteName(parts[0].trim())) {
    selectModule(parts[0].trim(), parts.slice(1).join("::").trim(), {
      preserveHash: true,
    });
  } else if (resolveRouteName(h.trim())) {
    selectModule(h.trim(), null, { preserveHash: true });
  } else {
    selectModule("Overview", null, {
      preserveHash: true,
      scrollAnchor: h.trim(),
    });
  }
}

document.querySelector(".skip-main")?.addEventListener("click", e => {
  e.preventDefault();
  $("content-area").focus();
});
document.addEventListener("keydown", (e) => {
  if (e.defaultPrevented || document.querySelector("dialog[open]")) return;
  if (e.key === "Escape") {
    const aside = $("aside");
    if (isDesktopNav()) {
      if (
        aside &&
        document.activeElement &&
        aside.contains(document.activeElement)
      )
        document.activeElement.blur();
      setDesktopNav(false);
    } else if (aside && aside.classList.contains("active")) toggleSidebar();
    e.preventDefault();
    return;
  }
  const targetTag = e.target && e.target.tagName;
  const typing = targetTag === "TEXTAREA" || targetTag === "SELECT" ||
    targetTag === "INPUT" ||
    (e.target && e.target.isContentEditable);
  if (!typing && !e.ctrlKey && !e.altKey && !e.metaKey &&
      (e.key === "ArrowLeft" || e.key === "ArrowRight")) {
    const video = visibleVideo();
    const controls = video && video.closest(".tour-media, .slideshow-stage")
      ?.querySelector(".video-controls");
    if (controls && controls.jumpChapter) {
      controls.jumpChapter(e.key === "ArrowRight" ? 1 : -1);
      e.preventDefault();
      return;
    }
  }
  if (
    targetTag === "INPUT" ||
    targetTag === "TEXTAREA" ||
    targetTag === "SELECT" ||
    targetTag === "BUTTON" ||
    targetTag === "A" ||
    targetTag === "SUMMARY" ||
    (e.target && e.target.isContentEditable)
  )
    return;
  if (e.ctrlKey || e.altKey || e.metaKey) return;
  if (e.key === " " || e.code === "Space") {
    const video = visibleVideo();
    if (video) {
      toggleVideo(video);
      e.preventDefault();
      return;
    }
  }
  if (e.key.length === 1) {
    const searchInput = $("search");
    if (searchInput) {
      document.body.classList.add("tour-past");
      searchInput.focus({ preventScroll: true });
      syncTourScroll();
      searchInput.value += e.key;
      scheduleSearch();
      e.preventDefault();
    }
  }
});

window.addEventListener("popstate", routeFromHash);
window.addEventListener("hashchange", routeFromHash);
routeFromHash();
setupTourScroll();
