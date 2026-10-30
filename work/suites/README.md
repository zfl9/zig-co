# work/suites

Entry points for the corpora the standard loop does not run. They are here rather than in
`work/tools/` because that tree is what an entry point calls; these are the entries. Being
off-line is what separates them from the `work/run-*.sh` family, not being optional.

On-demand suites. None is part of the water line: each needs something the ordinary loop does not
(qemu and Node for cross targets, a quiet machine for cost probes, ~90 seconds and the whole
generated corpus for the shape matrix).

| tool | how to run | produces |
|---|---|---|
| `run-cross-targets.sh` | `[--quick] [--suite S] [--filter K]`; needs `qemu-*-static`, Node, `flock`, GNU `find`/`timeout`, `file` | the cross-compile capability matrix: Linux 10 architectures × gnu/musl × 4 modes under qemu, wasm32-wasi under Node, wasm32-freestanding, Windows 3 architectures, macOS aarch64/x86_64 (including the x86_64 GOT-load link pin), BPF `build-obj`; 132 cases (`--quick` 43), logs under `work/log/run-cross-*` |
| `cross-target-probes/` | not run directly | the assertion-carrying `plain.zig` / `zprobe.zig` / `zprobe_bpf.zig` fixtures and the Node WASI runner that only the matrix above uses |
| `run-coroutine-cost-probes.sh` | `[--slow] [keyword...]`; builds under `work/tmp/coroutine-cost/` | the per-task memory and per-resume numbers for `tests-probe/coroutine-cost/`, with their method and caveats |
| `shape-matrix.py` | `gen` / `run` / `report` / `metrics` / `list`, behind `./work/run-shape.sh` | the shape matrix: 12 call-site shapes × 13 result types of legal programs, all of which must pass (`docs/conventions.md` §2) |
