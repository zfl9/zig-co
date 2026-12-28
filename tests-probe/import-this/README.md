# import-this -- current-module imports

The positive same-module case lives in `tests/import-this-module-root.zig` and runs through
`./work/run-tests.sh import-this`.

The remaining multi-module and standard-test comparisons need invocations the one-file matrix
engine does not carry, so run them from the repository root:

```sh
# Multi-module build: main and dep each resolve @import("this") to their own module, while a
# relative file in the same module shares that module's namespace.
./zig build-exe --dep dep \
  -Mroot=tests-probe/import-this/main.zig -Mdep=tests-probe/import-this/dep.zig \
  --cache-dir work/cache/local --global-cache-dir work/cache/global \
  -femit-bin=work/tmp/scratch/import-this.out
./work/tmp/scratch/import-this.out

# Standard zig test: @import("root") is the test runner, @import("this") is the tested module.
./zig test tests-probe/import-this/zig_test_root.zig \
  --cache-dir work/cache/local --global-cache-dir work/cache/global

# Reserved name rejection: both commands must fail before compiling.
./zig build-exe -Mthis=tests-probe/import-this/main.zig \
  --cache-dir work/cache/local --global-cache-dir work/cache/global \
  -femit-bin=work/tmp/scratch/import-this-reserved.out
./zig build-exe --dep this=dep \
  -Mroot=tests-probe/import-this/main.zig -Mdep=tests-probe/import-this/dep.zig \
  --cache-dir work/cache/local --global-cache-dir work/cache/global \
  -femit-bin=work/tmp/scratch/import-this-dep-reserved.out
```

The first reserved-name command must report `unable to add module 'this': conflicts with reserved
import name`; the second must report `unable to import as 'this': conflicts with builtin module`.
