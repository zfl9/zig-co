# work/suites

Entry points for the corpora the standard loop does not run. They are here rather than in
`work/tools/` because that tree is what an entry point calls; these are the entries. Being
off-line is what separates them from the `work/run-*.sh` family, not being optional.

Each one drives a corpus that needs something the ordinary loop does not: qemu and Node for the
cross-target matrix, a quiet machine and ReleaseFast for the cost probes. The corpora themselves
live under `tests-probe/` (`cross-targets/`, `coroutine-cost/`), beside the probes they are made of,
whose README explains why they are subdirectories: the probe matrix only runs `tests-probe/*.zig`.

| entry | how to run | produces |
|---|---|---|
| `run-cross-targets.sh` | `[--quick] [--suite S] [--filter K]`; needs `qemu-*-static`, Node, `flock`, GNU `find`/`timeout`, `file` | the cross-compile capability matrix over `tests-probe/cross-targets/`: Linux 10 architectures × gnu/musl × 4 modes under qemu, wasm32-wasi under Node, wasm32-freestanding, Windows 3 architectures, macOS aarch64/x86_64 (including the x86_64 GOT-load link pin), BPF `build-obj`; 132 cases (`--quick` 43), logs under `work/log/run-cross-targets-*` |
| `run-coroutine-cost-probes.sh` | `[--slow] [keyword...]`; builds under `work/tmp/coroutine-cost/` | the per-task memory and per-resume numbers for `tests-probe/coroutine-cost/`, with their method and caveats |
