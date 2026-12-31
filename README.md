<!-- nytrix-doc: {"audience":"user","featured":false,"group":"overview","order":0,"summary":"A statically typed native language with explicit machine boundaries."} -->
<div align="center">

<img src="etc/assets/images/logo.svg" alt="Nytrix" width="94">

# Nytrix

[![Version](https://img.shields.io/badge/version-0.15.0-2f6fed)](etc/docs/CHANGELOG.md)
[![License](https://img.shields.io/badge/license-MIT-green)](LICENSE)
[![Platforms](https://img.shields.io/badge/Linux%20%7C%20macOS%20%7C%20Windows-x86__64%20%7C%20arm64-lightgrey)](#install)

<!-- overview:intro -->

Statically typed multi-paradigm language built for speed.

<!-- overview:showcase -->

[Manual](https://nytrix.org/) · [Learn](etc/docs/learn/index.md) · [Specification](etc/docs/spec/index.md) · [Changelog](etc/docs/CHANGELOG.md)

</div>

<!-- overview:quick-start -->

<!--
# Nytrix

<div class="quick-start-list">
<div><b><img class="ico ico-xs ico-wrench" src="assets/website/svg/wrench.svg" alt="">Build</b><code>./make</code></div>
<div><b><img class="ico ico-xs ico-terminal" src="assets/website/svg/terminal.svg" alt="">REPL</b><code>ny</code></div>
<div><b><img class="ico ico-xs ico-check" src="assets/website/svg/check.svg" alt="">Format</b><code>ny fmt file.ny</code></div>
<div><b><img class="ico ico-xs ico-search" src="assets/website/svg/search.svg" alt="">Symbols</b><code>ny doc search --symbols print</code></div>
<div><b><img class="ico ico-xs ico-play" src="assets/website/svg/play.svg" alt="">Run</b><code>ny etc/assets/website/herodoc.ny</code></div>
</div>
-->

<!-- overview:body -->

<!-- overview:cards {"kind":"learn","title":"Learn","summary":"Start with a small program, then try drawing your first frame."} -->

<!-- overview:cards {"kind":"spec","title":"Specification","summary":"Exact language behavior, grammar, and diagnostics."} -->

<!-- overview:cards {"kind":"project","title":"Project","summary":"Contributing and release notes."} -->

<!-- overview:cards {"kind":"reference","title":"Reference","summary":"Explore the standard library and jump straight to the source."} -->

## First program

```ny
fn greet(str name) str {
    f"Hello, {name}!"
}
print(greet("Nytrix"))
```

Save it as `hello.ny` and run it.

```bash
./make ny hello.ny
```

Build a native executable with `-o`.

```bash
./make ny -o hello hello.ny
./hello
```

## Install

```bash
chmod +x make
./make
./make install
ny --version
```

If `./make` cannot be executed directly:

```bash
python3 ./make
```

## Language

```ny
assert(comptime{
  str(range(4).map(fn(i){ i + 2**5 }))
} == "[32, 33, 34, 35]", "comptime list")
```

## Project layout

| Path              | Purpose                                              |
| ----------------- | -----------------------------------------------------|
| `src/`            | Compiler, runtime, native backend, and tools         |
| `core/`           | Standard library                                     |
| `etc/labs/`       | Examples and larger projects                         |
| `etc/docs/`       | Manual, guides, specification, and API documentation |
| `etc/labs/tests/` | Tests, fixtures, and benchmarks                      |

Start with the [Learn guide](etc/docs/learn/index.md), use the
[specification](etc/docs/spec/index.md) for language contracts, and see
[recorded measurements](etc/docs/spec/stats.md) for benchmark results.

## Status

**Linux** is the most consistently tested path.

Nytrix is actively evolving. Check [current status and execution routes](etc/docs/learn/status.md) and the [language quick reference](etc/docs/learn/quirks.md) for backend support and capabilities.

> Nytrix is experimental and unaudited. Do not rely on it for security.

Pin a commit for reproducible builds and check the [Changelog](etc/docs/CHANGELOG.md) before upgrading.

## Community

Ask questions on [Discord](https://discord.gg/XQDR6DZWb), report bugs through
GitHub issues, or write to [nytrixlang@gmail.com](mailto:nytrixlang@gmail.com).

Compiler contributors can start with the [contribution guide](etc/docs/CONTRIBUTE.md).
