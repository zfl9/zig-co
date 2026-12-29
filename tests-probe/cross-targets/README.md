# Cross-target probe fixtures

Inputs for `./work/run-cross-targets.sh`. The probe matrix only scans top-level `tests-probe/*.zig`,
so a corpus with its own driver lives in a subdirectory. These are not the test corpus: they are
small, assertion-carrying probes compiled for every supported cross target.

| file | role |
|---|---|
| `ordinary.zig` | ordinary functions, `export fn`, and a `main` that returns non-zero on mismatch |
| `zprobe.zig` | ordinary function plus `zfn`, `@spawn`, `@yield`, and `@resume`; runs as an executable |
| `zprobe_bpf.zig` | the same z probe behind an `export fn probe`, so `build-obj` keeps the z code |
| `macho_got.zig` + `macho_got.c` | Zig-defined global plus a C reader that forces an x86_64 GOT load; links only when MachO GOT relaxation works |
| `run-wasi.js` | Node `node:wasi` runner that returns the wasm program's exit code |

The probes use a static `FixedBufferAllocator` so the measurement covers target code generation,
not the host allocator. `ordinary.zig` and `zprobe.zig` return 0 only when their expected values
match. `macho_got.zig`/`macho_got.c` are build-only on this host; their assertion is that the
Mach-O linker resolves and relaxes the C object's `X86_64_RELOC_GOT_LOAD` against the Zig global.
