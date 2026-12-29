# tests-probe -- probe staging area

Untriaged minimal repros and measurement fixtures live here. A probe is not a second test suite:
each is promoted to `tests/` with strict assertions, moved to `tests-reject/`, booked in
`tests-bug/`, or deleted. `./work/run-probe.sh [kw...]` scans only top-level `tests-probe/*.zig`;
subdirectories hold corpora with their own drivers.

## Top-level probes

Timing class (`./work/run-probe.sh -j8 perf-`):

| file | shape |
|---|---|
| `perf-wide-arms-400.zig` / `-ordinary` | 400 arms sharing one condition / same shape outside the pass |
| `perf-wide-sequence-400.zig` / `-ordinary` | 400 sequential aggregates with a trailing suspension / ordinary counterpart |
| `perf-deep-100-{buried,top,ordinary}.zig` | 100 nested runtime `if`s; suspend point innermost, after the nest, or absent |
| `perf-suspend-point-dense-100.zig` | 100 suspend points in one loop |

Placement and load-sharing probes (`./work/run-probe.sh`; each header states its expected reading):

| group | files | shape |
|---|---|---|
| call-result placement/load | `zcall-result-*.zig` | `.stack`/`.frame`/`.direct` call results: readers, anchors, loops, branches, blocks, and early exits |
| resume-value placement/load | `resume-value-*.zig` | direct/frame `@yield()` resume values: switch, loop, two yields, var initialization, repeated readers, branches |
| shared-placement fixtures | `zdirect-one-reader-loop.zig`, `zparam-read-three-times.zig`, `zspill-one-reader-loop.zig`, `zspill-arm-and-join.zig` | preheader/body grouping for direct, parameter, and spilled values |
| shape probes | `zcall-loop-reuse.zig`, `zcall-while-condition.zig` | a `zcall` site re-entered from a loop; a `zcall` in a `while` condition |
| direct-return chain | `zcall-result-chain-alias.zig` | `leaf -> middle -> outer` all `return zcall ...`; result pointer reaches `state.done` |
| frame-size fixture | `zero-local-frame-size.zig` | `frame-bytes:` of base vs zero-sized local vs `align(64)` local |
| parameter-load fixture | `param-load-natural-loop.zig` | stored parameters read in a non-suspending loop with runtime trip count |

## Subdirectories

| directory | entry point and contents |
|---|---|
| `coroutine-cost/` | `./work/run-coroutine-cost.sh`; task memory/resume cost instruments (readings in `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md`) |
| `cross-targets/` | `./work/run-cross-targets.sh`; fixtures for each supported cross target (`README.md` lists roles) |
| `cross-module-inline/` | manual two-module inlining probe; `README.md` holds commands and readings |
| `import-this/` | manual `@import("this")` multi-module and `zig test` fixture; `README.md` holds commands |
| `multi-module-context/` | manual two-module `ZContext` fixture; `README.md` holds the command |

`lib` is a symlink to `../tests/lib`, so probes import the same helpers from their own module root.

## Triage flow

Run `./work/run-probe.sh <keyword>` and record the verdict. PASS with a checked value goes to
`tests/` with strict assertions; graceful reject to `tests-reject/` with `// error:`; wrong value or
crash to `tests-bug/`; obsolete probes are deleted. A promoted probe leaves this directory. The full
booking and disposition contract is in `docs/conventions.md` §3.
