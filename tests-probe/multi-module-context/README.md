# multi-module-context -- main-module `ZContext` fixture

Two modules each declare a `ZContext`; the compiler must use the main module's context and
`on_finish` hook for every task. The program prints `hook=A` twice on success. Because
`./work/run-probe.sh` compiles one file per case, run this fixture from the repository root:

```sh
./zig build-exe --dep b \
  -Mroot=tests-probe/multi-module-context/a.zig \
  -Mb=tests-probe/multi-module-context/b.zig \
  --cache-dir work/cache/local --global-cache-dir work/cache/global \
  -femit-bin=work/tmp/scratch/mmc.out
./work/tmp/scratch/mmc.out
```
