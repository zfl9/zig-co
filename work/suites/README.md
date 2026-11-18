# work/suites

Entry points for the corpora the standard loop does not run. They are here rather than in
`work/tools/` because that tree is what an entry point calls; these are the entries. Being
off-line is what separates them from the `work/run-*.sh` family, not being optional.

Each one drives a corpus that needs something the ordinary loop does not: qemu and Node for the
cross-target matrix, a quiet machine and ReleaseFast for the cost probes, or -- for the `for`
iterator protocol -- a corpus deliberately kept apart from the z acceptance set, whose batch roots
key on `ZTaskContext` and whose cases have nothing to do with this language feature. The corpora
themselves live under `tests-probe/` (`cross-targets/`, `coroutine-cost/`, `iterator/`,
`iterator-reject/`), beside the probes they are made of, whose README explains why they are
subdirectories: the probe matrix only runs `tests-probe/*.zig`.

The name of an entry is the name of the corpus it drives: `run-<corpus>.sh` runs
`tests-probe/<corpus>/`. That is why there is no `-probes` suffix on the cost driver -- the corpus
is `coroutine-cost`, and the suffix named the tree the corpus already lives in.

What each one leaves behind differs, because what it produces differs. A matrix run keeps a
transcript with per-case verdicts under `work/log/run-<corpus>-<stamp>/` like every other suite; the
cost run's product is a table of numbers on stdout, recorded in `docs/discussions/`, so it keeps only
the throwaway binaries and compile logs in `work/tmp/<corpus>-<stamp>/` and takes no run directory.

| entry | how to run | produces |
|---|---|---|
| `run-cross-targets.sh` | `[--quick] [--suite S] [--filter K]`; needs `qemu-*-static`, Node, `flock`, GNU `find`/`timeout`, `file` | the cross-compile capability matrix over `tests-probe/cross-targets/`: Linux 10 architectures × gnu/musl × 4 modes under qemu, wasm32-wasi under Node, wasm32-freestanding, Windows 3 architectures, macOS aarch64/x86_64 (including the x86_64 GOT-load link pin), BPF `build-obj`; 132 cases (`--quick` 43), logs under `work/log/run-cross-targets-*` |
| `run-coroutine-cost.sh` | `[--slow] [keyword...]`; builds under `work/tmp/coroutine-cost-<stamp>/` | the per-task memory and per-resume numbers for `tests-probe/coroutine-cost/`, with their method and caveats |
| `run-iterator.sh` | `[-jN] [keyword...]` | the `for` iterator protocol matrix over `tests-probe/iterator/`: language behavior with no z dialect involved, kept out of the z acceptance corpus; follows the engine's PASS/RUNFAIL vocabulary and keeps `work/log/run-iterator-*`. Its value assertions use `tests-probe/iterator/lib/assert.zig`, a panic-based assertion, because `std.debug.assert` is removed in ReleaseFast |
| `run-iterator-reject.sh` | `[-jN] [keyword...]` | the expected rejections for the same protocol over `tests-probe/iterator-reject/`; green is REJECT, each case pins its diagnostic with `// error:` / `// note:` annotations, and `annot`/`dup` read this suite's transcript beside the main reject one |
