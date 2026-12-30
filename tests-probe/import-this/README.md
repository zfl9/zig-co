# import-this -- current-module imports

The one-file matrix engine covers the positive same-module case (`tests/import-this-module-root.zig`,
run with `./work/run-tests.sh import-this`). Run the remaining multi-module and `zig test` cases from
the repository root:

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

# A module named this is allowed (here it is the root module); @import("this") still resolves to
# the importing file's own module.
./zig build-exe -Mthis=tests-probe/import-this/main.zig \
  --cache-dir work/cache/local --global-cache-dir work/cache/global \
  -femit-bin=work/tmp/scratch/import-this-named.out
./work/tmp/scratch/import-this-named.out

# Reserved import name rejection: --dep cannot bind the alias this; it must fail before compiling.
./zig build-exe --dep this=dep \
  -Mroot=tests-probe/import-this/main.zig -Mdep=tests-probe/import-this/dep.zig \
  --cache-dir work/cache/local --global-cache-dir work/cache/global \
  -femit-bin=work/tmp/scratch/import-this-dep-reserved.out
```

The reserved-name command must report `unable to import as 'this': conflicts with reserved import
name`. The `main-module-context` gate (`work/gates/check-main-module-context.sh`) automates the
same-module, multi-module, `zig test` and reserved import-name checks.
