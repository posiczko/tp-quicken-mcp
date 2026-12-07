# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project state

`tp-quicken-mcp` is an MCP server (for Quicken) written in Zig. The repo is still the
unmodified `zig init` scaffold: `src/` holds template code only, and there are no
dependencies, README, or ADRs yet. Replace the template code as real functionality lands.

## Toolchain

Zig **0.17.1** (`minimum_zig_version` in `build.zig.zon`). APIs differ sharply from older
Zig: `main` takes `std.process.Init`, I/O goes through an explicit `std.Io` instance, and
`std.ArrayList` is unmanaged (allocator passed per call). Load the `zig-0.17` skill before
writing or reviewing Zig here; reach for the other `zig-*` skills by topic (build system,
JSON, testing, HTTP).

## Commands

- Build: `zig build` (output in `zig-out/bin/tp_quicken_mcp`)
- Run: `zig build run -- <args>`
- All tests: `zig build test --summary all`
- Single test in the library module: `zig test src/root.zig --test-filter "<name substring>"`
  (`src/main.zig` imports the `tp_quicken_mcp` module, so its tests only run via `zig build test`)
- Fuzz: `zig build test --fuzz -Doptimize=ReleaseFast`
- Format: `zig fmt .`
- Full rebuild: `zig build clean` (removes `zig-out/` and `.zig-cache/` in the build root only;
  a custom `--prefix` and the global package cache are left alone)

## Layout

`build.zig` defines two modules with separate test runners:

- `tp_quicken_mcp` (root `src/root.zig`): the reusable library module, exported to
  package consumers. Business logic belongs here.
- The executable's root module (`src/main.zig`): thin entry point that imports
  `tp_quicken_mcp`. An MCP server over stdio must keep stdout for protocol messages only;
  send diagnostics to stderr (`std.debug.print` / `std.log`).

New source files are only reachable by consumers if re-exported from `src/root.zig`.
