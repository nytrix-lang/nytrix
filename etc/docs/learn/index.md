<!-- nytrix-doc: {"audience":"user","featured":true,"group":"learn","order":0,"summary":"Choose a practical route through Nytrix tutorials, language guides, and workflows."} -->
# Learn Nytrix

Start with a small program, then choose a guide for your task.

Prerequisites: none; start with the [first program](start.md).

## How to read these docs

- **Learn** pages teach workflows and concepts with examples.
- **Spec** pages define language rules and implementation boundaries.
- **Recipes** in [Start](start.md#recipes) are copy-paste starting points;
  check linked contracts before adapting them.

Next:

- [Start](start.md) — compile and run a program.
- [Quick reference](quirks.md) — check syntax and behavior surprises.
- [Specification](../spec/index.md) — look up exact language rules.

## Start here

1. [Start](start.md): compile and run a file, then read one annotated program.
2. [Programs](programs.md): organize files, imports, and entry points.
3. [Tooling](tooling.md): find an exported function with `ny doc`.

## First concepts

- [Quick reference](quirks.md) for syntax and behavior that commonly surprise
  users.
- [Currying and partial application](currying.md) for binding leading function
  arguments and adapting binary callables.
- [Numbers](numbers.md), [ownership](debugging.md#ownership), [effects](effect.md),
  [proofs](proofs.md), and [compile-time programming](comptime.md).
- [Concurrency](concurrency.md) and [native interfaces](native.md) when your
  program needs those boundaries.

## Application guides

- [Networking](networking.md), [UI](ui.md), and [Rendering](rendering.md),
  including [navigation](rendering.md#navigation) and
  [browser and WebAssembly](rendering.md#browser-and-webassembly).
- [Recipes](start.md#recipes) for short task-oriented patterns.

## Workflows

- [Build](build.md), [testing](debugging.md#testing), [tooling](tooling.md),
  [porting reference code](porting.md), and
  [troubleshooting](debugging.md#troubleshooting).
- [REPL](repl.md) for interactive use; [packages](packages.md) for dependency
  workflows.
- [Browser and WebAssembly](rendering.md#browser-and-webassembly) for the browser target and its host
  boundary; [programs](programs.md#runnable-projects) for runnable projects.
- [Performance](performance.md) for timing, profiles, and contention;
  [compiler debugging](debugging.md) for diagnostics and pass isolation.
- [Recorded measurements](../spec/stats.md) for historical experiments, not
  current performance guarantees; [execution routes](status.md#execution-routes)
  for execution-path differences.

## Project boundaries

[Status and execution routes](status.md) covers current support, adoption, and known limits.
[Architecture](../spec/architecture.md) is for contributors who need to locate a
compiler subsystem.
