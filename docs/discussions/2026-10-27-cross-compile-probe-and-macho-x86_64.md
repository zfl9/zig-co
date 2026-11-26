# LLVM 后端交叉编译矩阵与 x86_64-macos MachO 回归

日期：2026-10-27。状态：**已修复并钉住**。

- 探针：`tests-probe/cross-targets/`
- 驱动：`work/suites/run-cross-targets.sh`（不在常规 `work/run-*.sh` 循环内：它需要 qemu-static 与 Node）
- 修复：`src/link/MachO/Atom.zig` 的 `x86_64.relaxGotLoad` 与 `x86_64.relaxTlv` 重分类为 `.macho_linker`
- 钉子：`macos_x86_64_{Debug,ReleaseSafe}_{ordinary,zprobe,got_load}` 六个 case

本文记录矩阵口径、当前结果、回归根因与修复，以及为什么停在 feature 重分类。
锚点用函数名而不是行号：行号随树漂移，函数名可以直接定位。

## 1. 结论

1. **LLVM 后端的交叉编译主路径正常**：Linux 十个架构 × `gnu`/`musl` × 四个优化档，
   共 **80/80** 构建并用 qemu-static 运行通过；z 探针（普通 `fn` + `zfn` + `@spawn`/`@yield`/`@resume`）
   没有出现目标相关的语义偏差。
2. **wasm32-wasi 正常**：ordinary 与 zprobe 各四个优化档，共 **8/8** 构建并在 Node `node:wasi`
   下运行通过；`wasm32-freestanding` 的 ordinary/zprobe 也 **8/8** 构建通过。
3. **Windows 三架构正常构建**：x86_64 / x86 / aarch64 × 四个优化档的 zprobe，再加三个
   ReleaseSafe ordinary，共 **15/15** 构建通过；本机没有 wine，未做运行验证。
4. **macOS aarch64 正常构建**：四个优化档的 zprobe 加 ReleaseSafe ordinary，共 **5/5** 构建通过；
   产物有 `LC_MAIN`，arm64 产物带 ad-hoc `LC_CODE_SIGNATURE`。
5. **唯一确认的回归是 x86_64-macos，已修复**：`Debug`/`ReleaseSafe` 链接阶段编译器 abort，
   `ReleaseFast`/`ReleaseSmall` 正常；上游 0.15.2 同目标四个档都正常。根因不是 z lowering，
   而是 **MachO 链接器保留了，但它的 x86_64 TLV/GOT relaxation 仍然依赖被 `llvm_only` 裁掉的
   `.x86_64_backend` feature**。普通空程序也复现。修复把两处 `dev.check` 重分类为
   `.macho_linker`，见 §4；修复后该目标 **8/8** 构建通过。
6. **BPF 没有新增回归**：`build-exe` 与上游一样失败；`build-obj` 可以在
   `ReleaseFast`/`ReleaseSmall` 生成真实 eBPF 代码。eBPF 生态本来就不做静态链接，
   这不是本 fork 引入的问题。

## 2. 探针与判定口径

### 2.1 探针

探针在 `tests-probe/cross-targets/`：

| 文件 | 作用 |
|---|---|
| `ordinary.zig` | 普通函数、循环、导出函数；`main` 返回 `u8`，结果不对返回非 0 |
| `zprobe.zig` | 普通函数 `sum_ordinary` + `zfn worker`；`main` 用 `@spawn` 启动，循环 `@resume` 直到终态，校验 `state.done` 的 payload |
| `zprobe_bpf.zig` | 同一 z 逻辑的 `export fn probe` 包装，供 `build-obj` 保留 z 代码 |
| `macho_got.zig` + `macho_got.c` | Zig 导出的全局加一个 C 读取者，强制产生 `X86_64_RELOC_GOT_LOAD`，只有 GOT relaxation 正常时才能链接 |
| `run-wasi.js` | Node `node:wasi` 运行器，返回 wasm 程序的真实退出码 |

`zprobe.zig` 使用静态 `[16384]u8 align(16)` 的 `FixedBufferAllocator`，避免把宿主分配器行为混进
目标能力测试。

### 2.2 运行器

- Linux：`build-exe -target <arch>-linux-{musl,gnu}`，再用对应的
  `/usr/bin/qemu-<arch>-static` 执行。`gnu` 产物也是 Zig 默认的静态链接，所以 qemu-static
  不需要 `-L`；`musl` 与 `gnu` 都实际跑过。
- wasm32-wasi：`build-exe -target wasm32-wasi`，用 `run-wasi.js`（Node `node:wasi`，`preview1`）
  执行。运行器返回真实退出码；用 `pub fn main() u8 { return 7; }` 做过阴性对照，确认 rc=7
  不会被吞掉。
- macOS / Windows：只验证交叉构建产物；本机没有 wine，也没有 Mach-O 运行器。
- BPF：只做 `build-obj` 与 `build-exe` 的构建面验证；没有 eBPF loader/runner。

### 2.3 优化档

Linux 与 wasm 跑 `Debug` / `ReleaseSafe` / `ReleaseFast` / `ReleaseSmall` 四档；
Windows / macOS 也跑四档。BPF 只跑 `ReleaseFast`/`ReleaseSmall`，原因见 §3.5。

## 3. 矩阵结果

| 目标 | 构建 | 运行 | 结果 |
|---|---|---|---|
| Linux：x86_64 / x86 / arm / aarch64 / mips(BE/LE) / mips64(BE/LE) / loongarch64 / riscv64，gnu + musl | PASS | qemu-static | **80/80** |
| wasm32-wasi，ordinary + zprobe | PASS | Node WASI | **8/8** |
| wasm32-freestanding，ordinary + zprobe | PASS | 未跑 | **8/8 build** |
| Windows：x86_64 / x86 / aarch64，gnu（四档 zprobe + ReleaseSafe ordinary） | PASS | 无 wine | **15/15 build** |
| macOS aarch64（四档 zprobe + ReleaseSafe ordinary） | PASS | 无 runner | **5/5 build** |
| macOS x86_64（四档 zprobe + Debug/ReleaseSafe ordinary + Debug/ReleaseSafe GOT-load） | PASS（修复后） | 未跑 | **8/8 build** |
| BPF bpfel / bpfeb | `build-obj` PASS；`build-exe` FAIL | 无 runner | **8/8 obj** |

落档时矩阵共 **132 个 case**：Linux 80 + wasm 16 + Windows 15 + macOS 13 + BPF 8。

### 3.1 Linux

覆盖的目标：

```text
x86_64-linux-musl        x86_64-linux-gnu
x86-linux-musl           x86-linux-gnu
arm-linux-musleabihf     arm-linux-gnueabihf
aarch64-linux-musl       aarch64-linux-gnu
mips-linux-musl          mips-linux-gnu
mipsel-linux-musl        mipsel-linux-gnu
mips64-linux-musl        mips64-linux-gnuabi64
mips64el-linux-musl      mips64el-linux-gnuabi64
loongarch64-linux-musl   loongarch64-linux-gnu
riscv64-linux-musl       riscv64-linux-gnu
```

每个目标四个优化档，`build-exe` 后由 qemu-static 执行，全部 rc=0。覆盖到：

- 32 位 x86/ARM 与 64 位 aarch64/riscv64；
- mips/mipsel 与 mips64/mips64el（32/64 位、大/小端）；
- loongarch64；
- glibc 与 musl 两条 libc 路径；
- Debug 与三个 Release 档。

z 任务语义在以上目标上没有出现字节序、指针宽度或 ABI 差异。

`arm-linux-*eabihf` 的默认 CPU 是 Zig 的 ARMv6KZ 基线（VFP），不是 ARMv7；矩阵只测
目标默认 CPU，不扫 `-mcpu` 变体。

### 3.2 wasm

- `wasm32-wasi`：ordinary 与 zprobe 各四档，Node WASI 执行 rc=0。
- `wasm32-freestanding`：ordinary 与 zprobe 各四档，`build-exe` 通过；模块导出 `memory` 与 `_start`，
  没有 imports。未在裸 wasm 环境执行。
- zprobe 在 wasm 上通过，说明 `@spawn`/`@yield`/`@resume` 的 lowering 不依赖宿主 OS 或本地链接器路径。

### 3.3 Windows

`x86_64-windows-gnu`、`x86-windows-gnu`、`aarch64-windows-gnu` 四档全部构建通过；
PE 头分别为 AMD64、I386、ARM64，Subsystem 为 console。未做运行验证。

### 3.4 macOS

- `aarch64-macos`：四档构建通过；`LC_MAIN` 存在，arm64 产物有 ad-hoc `LC_CODE_SIGNATURE`。
- `x86_64-macos`：修复前 `ReleaseFast`/`ReleaseSmall` 通过、`Debug`/`ReleaseSafe` 在链接阶段
  abort；修复后四档 zprobe、`Debug`/`ReleaseSafe` ordinary 与两个 GOT-load pin 全部构建通过。
  根因见 §4。

### 3.5 BPF

`bpfel-freestanding` 与 `bpfeb-freestanding`：

- `build-exe`：失败，报 `LLVM ERROR: unable to allocate function return #1`；上游 0.15.2 同样失败。
  带 `-fno-compiler-rt` 时进一步落到 `ld.lld: unsupported e_machine value: 247`。
- `build-obj`：ordinary 与 z-export 探针在 `ReleaseFast`/`ReleaseSmall` 都能生成 ELF64 eBPF 对象；
  z 探针能看到 `worker` 与 `probe` 符号及 `@yield` 展开的状态机。
- `Debug`/`ReleaseSafe` 的 z object 会报 `aggregate returns are not supported`，
  来自 `std.heap.FixedBufferAllocator` / `Allocator` 的聚合返回；这是 LLVM BPF 后端的限制，
  不是 z lowering 的问题。上游 ordinary `Debug` 也会因 `abort` builtin 失败。

## 4. x86_64-macos 回归

### 4.1 症状

最小复现只需：

```zig
pub fn main() void {}
```

```sh
./zig build-exe simple.zig -target x86_64-macos -O Debug
./zig build-exe simple.zig -target x86_64-macos -O ReleaseSafe
```

修复前两者都在链接阶段 abort；编译器崩溃栈的关键帧是：

```text
link.MachO.Atom.x86_64.relaxTlv
  -> dev.check(.x86_64_backend)
  -> PanicSwitch.dispatch(...)
```

`-O ReleaseFast` / `-O ReleaseSmall` 可以通过。`-fsingle-threaded` 也能让 Debug/ReleaseSafe 通过。

### 4.2 代码路径

`src/dev.zig` 的 `llvm_only` 分类在 backend/linker 上关闭 `.x86_64_backend` 等自研后端，
保留 `.llvm_backend`、`.lld_linker`、`.macho_linker`。MachO 链接器保留，但它内部的
x86_64 TLV/GOT relaxation 仍是一条指令改写路径：

```text
src/link/MachO/Atom.zig
    x86_64.relaxGotLoad(...)   -> dev.check(.macho_linker)
    x86_64.relaxTlv(...)       -> dev.check(.macho_linker)
```

也就是说，**保留 MachO 链接器是对的，但保留的链接器内部还有一条 x86_64 指令改写路径**：
TLV/GOT relocation 需要把 `mov` 改成 `lea`，这个改写用到了 x86_64 的反汇编器/编码器。
修复前的 `dev.check(.x86_64_backend)` 把这条路径错误地归类成“需要自研 x86_64 codegen 后端”，
在 `llvm_only` 下于是变成运行时 panic。

这条路径不是完整的 x86_64 后端：它只导入
`arch/x86_64/{bits,encoder,Disassembler,Encoding}.zig`，不导入 `Mir.zig` / `CodeGen.zig` /
`Lower.zig` / `Emit.zig` 的代码生成逻辑。问题在于 feature 分类太粗，不是链接器缺失。

同类检查还在 `src/link/Elf/Atom.zig`（11 处）与 `src/link/Dwarf.zig`（2 处）。当前 `llvm_only`
下 ELF 链接器关闭，且 `Dwarf.init` 的 x86_64 `eh_frame` 只在 ELF 目标启用，所以这两处不会命中；
如果以后恢复自研 ELF 链接器，需要按同一原则重新分类它的指令路径，而不是重新打开 codegen 后端。

### 4.3 为什么只有 Debug/ReleaseSafe 触发

x86_64 Mach-O 的 TLV relocation 来自 threadlocal 变量。`std.debug` 里有：

```text
lib/std/debug.zig
threadlocal var panic_stage: usize = 0;
```

Debug/ReleaseSafe 会引用 panic 路径，因此 `panic_stage` 的 threadlocal 存储进入二进制，
产生 `X86_64_RELOC_TLV`，走到 `relaxTlv`。ReleaseFast/ReleaseSmall 不引用这条 panic 路径，
没有 TLV relocation，所以不触发。`-fsingle-threaded` 把 threadlocal 降成非 TLV 形态，也绕开。

这不是“z 代码才有”的问题；`pub fn main() void {}` 同样复现。

### 4.4 上游对照

上游 0.15.2（当时 `/usr/local/bin/zig`）对同样的 ordinary 探针：x86_64-macos 四档全 PASS，
aarch64-macos ReleaseSafe PASS。所以这是 fork 的裁剪回归，不是上游 Zig 的既有缺陷。

### 4.5 修复与代价

修复只改两处相同的 feature 门（另在 `x86_64` struct 上补一段注释），`dev.zig` 的分类与
x86_64 codegen 后端都不动：

```diff
-        dev.check(.x86_64_backend);
+        dev.check(.macho_linker);
```

两处分别是 `relaxGotLoad` 与 `relaxTlv`。理由：这两个函数只被 MachO 链接器的 TLV/GOT
relocation 路径调用；它们需要的是 x86_64 指令解码/编码，不是 x86_64 codegen 后端；
`llvm_only` 已启用 `.macho_linker`，所以检查通过。如果某个构建连 MachO 链接器都没有，
检查仍然保留，语义比 `.x86_64_backend` 更准确。

落档读数（2026-10-27）：修复使 stage3 二进制增加 488,328 字节（+0.69%）。`nm -C` 只出现
`arch.x86_64.encoder`/`Disassembler`/`bits` 符号，`CodeGen`/`Lower`/`Emit` 为 0；
`MultiArrayList(arch.x86_64.Mir.*)` 的 4 个 debug helper 来自 `bits.zig` 的类型 import，
不是 Mir 代码生成入口。

产物上，原 TLV 站点已是 `leaq _debug.panic_stage(%rip), %rdi`；旧编译器在 GOT-load fixture
上崩溃于 `relaxGotLoad`，新编译器产出 `leaq _foo(%rip), %rax`，最终 Mach-O 没有残留 relocation。

结论：**0.69% 的增长可接受，停在重分类**；不实施窄改写器，理由见 §5。

## 5. 不做的方向

| 方向 | 为什么不做 / 何时重开 |
|---|---|
| 只实现 MOV → LEA 的小改写器 | 收益是省掉上面的 0.69%，代价是把 ISA 知识复制进链接器，并要用测试钉住允许的形状（无 REX、带 REX、SIB、prefix、寄存器形式拒绝）。当前没有体积压力。若重开，不应继续依赖固定的 `rel_offset - 3` 起点，应由改写器拿完整 `code` 与 offset 自己定位 opcode。 |
| 新增 `x86_64_linker_relax` / `x86_64_codec` feature | 语义更显式，但要多改 `dev.zig` 的分类与断言；当前只有 MachO 这一条活路径。等别的 linker 也要在无 codegen 后端的构建里做指令改写时再引入。 |
| 用 `ld64.lld` 替代 MachO 链接器 | `hasLldSupport` 明确排除 MachO；`-flld` 直接报 `using LLD to link macho files is unsupported`；还会丢 ad-hoc 签名和增量。 |
| 重新启用 `.x86_64_backend` | 会带回 11 MiB 级 `CodeGen.zig` 及 Mir/Lower/Emit，违背瘦身目标。 |
| 只让 `std.debug.panic_stage` 在 macOS 上不 threadlocal | 只绕过当前 TLV 触发点；用户 TLS、GOT load 仍会走到同一条被裁掉的路径。 |
| 只依赖 `-fsingle-threaded` / ReleaseFast / ReleaseSmall | 是 workaround，不是修复；改变语义或优化档，不能算 x86_64-macos 能力恢复。 |
| 让 LLVM 直接发 `lea` 而不发需要 relaxation 的 `mov` | 只覆盖本编译器生成的代码；外部对象/汇编仍需要链接器处理，不能作为通用修复。 |

## 6. 验证

```sh
# 与回归相关的六个 case（Debug/ReleaseSafe × ordinary/zprobe/GOT-load）
./work/suites/run-cross-targets.sh --suite macos --filter macos_x86_64 --modes Debug,ReleaseSafe

# 日常快速门：ReleaseSafe（BPF 仍跑 ReleaseFast/ReleaseSmall）
./work/suites/run-cross-targets.sh --quick

# 全矩阵
./work/suites/run-cross-targets.sh -j4
```

脚本自己完成 `build-exe`、`file` 检查和 `LC_MAIN`/arm64 `LC_CODE_SIGNATURE` 检查；
每个 case 的完整命令与编译日志在 `work/log/run-cross-targets-*/cases/`，二进制在本次运行的
`work/tmp/cross-targets-*/binaries/`。脚本默认要求 stage3 与当前源码 fingerprint 一致；
只做代码阅读或旧产物复验时加 `--allow-stale`。

钉子：

- `ordinary` 的 `std.debug.panic_stage` 就是触发这次回归的 `threadlocal var`，四个
  Debug/ReleaseSafe ordinary/zprobe case 覆盖 `relaxTlv`。
- `macho_got.zig` + `macho_got.c` 让 C 对象读取 Zig 导出的全局，强制产生
  `X86_64_RELOC_GOT_LOAD`；`macos_x86_64_{Debug,ReleaseSafe}_got_load` 在旧编译器上链接阶段
  崩溃，在新编译器上链接成功。
- `zprobe` 覆盖 `@spawn`/`@yield`/`@resume` 在各目标上的展开。

## 7. 边界

- macOS 与 Windows 只验证了构建，没有实际运行；macOS x86_64 的“已修复”最终必须在真机/CI 上
  执行一次。
- BPF 没有 loader/runner，只有对象文件面验证；`build-exe` 的失败是上游 LLD 限制，不是本 fork 的回归。
- 矩阵只测目标默认 CPU，不扫 `-mcpu` 变体。
- 交叉矩阵是经验覆盖，不是“任意合法程序”的证明。

## 8. 参考锚点

| 主题 | 锚点 |
|---|---|
| `llvm_only` 的 backend/linker 分类 | `src/dev.zig` 的 `Env.supports` `.llvm_only` 分支 |
| MachO 的 x86_64 relaxation | `src/link/MachO/Atom.zig` 的 `x86_64.relaxGotLoad` / `x86_64.relaxTlv` |
| GOT-load 回归 fixture | `tests-probe/cross-targets/macho_got.zig` + `macho_got.c` |
| 上游 linker 的同类检查 | `src/link/Elf/Atom.zig`（11 处）、`src/link/Dwarf.zig`（2 处） |
| `panic_stage` threadlocal | `lib/std/debug.zig` 的 `threadlocal var panic_stage` |
| 保留 MachO 的设计理由 | `src/dev.zig` 的 `.llvm_only` 分支注释：ad-hoc 签名与增量 |
| 探针源码 | `tests-probe/cross-targets/{ordinary,zprobe,zprobe_bpf,macho_got}.zig`，`macho_got.c` |
| WASI 运行器 | `tests-probe/cross-targets/run-wasi.js` |
| 一键矩阵 | `work/suites/run-cross-targets.sh` |
