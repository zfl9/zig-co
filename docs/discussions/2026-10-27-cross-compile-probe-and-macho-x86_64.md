# LLVM 后端交叉编译探针：矩阵结果与 x86_64-macos MachO 回归调研

> **落档（2026-10-27）**：只读调研，未修改 `work/zig-src` 源码。
> 探针源码在 `work/tools/cross-target-probes/`；一键矩阵是 `work/tools/check-cross-targets.sh`；
> 本文记录测试矩阵、回归证据和修复方案比较。
>
> **测试编译器**：`0.15.2+ztask.0233bea08b6cad98e075972cf64e00cfef4c4751019e9443b6f50a91dbc10beb`
> （stage3 于 2026-10-27 10:52 重建；测试时 HEAD `8537fa5e`）。
> 文中行号是本次树上的时点读数，函数名锚点可用于重定位。

## 1. 结论先行

1. **LLVM 后端的交叉编译主路径正常**：Linux 十二个架构 × `gnu`/`musl` × 四个优化档，
   共 **96/96** 构建并用 qemu-static 运行通过；z 探针（普通 `fn` + `z_fn` + `@spawn`/`@yield`/`@resume`）
   没有出现目标相关的语义偏差。初始七个架构是 **56/56**（编译 `0233bea0`），后来补入的
   mips64/mips64el、powerpc64le、s390x、loongarch64 是 **40/40**（编译 `a123e400`）。
2. **wasm32-wasi 正常**：plain 与 zprobe 各四个优化档，共 **8/8** 构建并在 Node `node:wasi` 下运行通过；
   `wasm32-freestanding` 的 plain/zprobe 也都能构建。
3. **Windows 三架构正常构建**：x86_64 / x86 / aarch64 × 四个优化档的 zprobe，再加三个
   ReleaseSafe plain，共 **15/15** 构建通过；本机没有 wine，未做运行验证。
4. **macOS aarch64 正常构建**：四个优化档的 zprobe 加 ReleaseSafe plain，共 **5/5** 通过；
   产物有 `LC_MAIN`，arm64 产物带 ad-hoc `LC_CODE_SIGNATURE`。
5. **唯一确认的回归是 x86_64-macos**：`Debug`/`ReleaseSafe` 链接阶段编译器 abort，
   `ReleaseFast`/`ReleaseSmall` 正常；上游 0.15.2 同目标四个档都正常。
   根因不是 z lowering，而是 **MachO 链接器保留了，但它的 x86_64 TLV/GOT relaxation 仍然依赖被 `llvm_only` 裁掉的
   `x86_64_backend` feature**。普通空程序也复现。
6. **BPF 没有新增回归**：`build-exe` 与上游一样失败；`build-obj` 可以在 `ReleaseFast`/`ReleaseSmall`
   生成真实 eBPF 代码。eBPF 生态本来就不做静态链接，这不是本 fork 引入的问题。

## 2. 探针与判定口径

### 2.1 探针

探针固定放在 `work/tools/cross-target-probes/`：

- `plain.zig`：普通函数、循环、导出函数；`main` 返回 `u8`，结果不对返回非 0。
- `zprobe.zig`：普通函数 `sum_plain` + `z_fn worker`；`main` 用 `@spawn` 启动，
  循环 `@resume` 直到终态，校验 `state.done` 的 payload。
- `zprobe_bpf.zig`：同一 z 逻辑的 `export fn probe` 包装，供 `build-obj` 保留 z 代码。
- `run-wasi.js`：Node `node:wasi` 运行器。

zprobe 的核心形状：

```zig
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct { inc: u32 = 1 };
};

fn sum_plain(a: u32, b: u32) u32 {
    return a * 3 + b;
}

z_fn worker(limit: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < limit) : (i += 1) {
        const event = @yield();
        acc += 1 + event.inc;
    }
    return acc;
}

pub fn main() u8 {
    var fba = std.heap.FixedBufferAllocator.init(&task_storage);
    const task = @spawn(fba.allocator(), worker, .{3}) catch return 2;
    while (task.state == .yielded) @resume(task, .{ .inc = 2 });
    const got = switch (task.state) {
        .done => |value| value,
        else => return 3,
    };
    return if (got == 9 and sum_plain(2, 3) == 9) 0 else 1;
}
```

`task_storage` 是静态 `[16384]u8 align(16)`，避免把宿主分配器行为混进目标能力测试。

### 2.2 运行器

- Linux：`build-exe -target <arch>-linux-{musl,gnu}`，再用对应的
  `/usr/bin/qemu-<arch>-static` 执行。`gnu` 产物也是 Zig 默认的静态链接，所以 qemu-static
  不需要 `-L`；`musl` 与 `gnu` 都实际跑过。
- wasm32-wasi：`build-exe -target wasm32-wasi`，用 `work/tools/cross-target-probes/run-wasi.js`
  （Node `node:wasi`，`preview1`）执行。运行器返回真实退出码；用 `pub fn main() u8 { return 7; }`
  做过阴性对照，确认 rc=7 不会被吞掉。
- macOS / Windows：只验证交叉构建产物；本机没有 wine，也没有 Mach-O 运行器。
- BPF：只做 `build-obj` 与 `build-exe` 的构建面验证；没有 eBPF loader/runner。

### 2.3 优化档

Linux 与 wasm 跑 `Debug` / `ReleaseSafe` / `ReleaseFast` / `ReleaseSmall` 四档；
Windows / macOS 也跑四档。BPF 另外记录 `Debug`/`ReleaseSafe` 的已知后端限制。

## 3. 矩阵结果

| 目标 | 构建 | 运行 | 结果 |
|---|---|---|---|
| Linux：x86_64 / x86 / arm / aarch64 / mips(BE/LE) / mips64(BE/LE) / powerpc64le / s390x / loongarch64 / riscv64，gnu + musl | PASS | qemu-static | **96/96**（初始 7 架构 56/56 + 扩展 5 架构 40/40） |
| wasm32-wasi，plain + zprobe | PASS | Node WASI | **8/8** |
| wasm32-freestanding，plain + zprobe | PASS | 未跑 | **8/8 build** |
| Windows：x86_64 / x86 / aarch64，gnu（四档 zprobe + ReleaseSafe plain） | PASS | 无 wine | **15/15 build** |
| macOS aarch64（四档 zprobe + ReleaseSafe plain） | PASS | 无 runner | **5/5 build** |
| macOS x86_64（四档 zprobe + Debug/ReleaseSafe plain） | ReleaseFast / ReleaseSmall PASS；Debug / ReleaseSafe FAIL | 未跑 | **2 PASS / 4 FAIL，见 §4** |
| BPF bpfel / bpfeb | `build-obj` ReleaseFast/Small PASS；`build-exe` FAIL | 无 runner | **8/8 obj，见 §3.5** |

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
powerpc64le-linux-musl   powerpc64le-linux-gnu
s390x-linux-musl         s390x-linux-gnu
loongarch64-linux-musl   loongarch64-linux-gnu
riscv64-linux-musl       riscv64-linux-gnu
```

前七个架构是初始 `0233bea0` 矩阵的 **56/56**；后五个架构是后来补入脚本的 **40/40**
（stage3 `a123e400`，四个优化档，qemu-static 全部 rc=0）。当前脚本的 Linux suite 是
**12 架构 × 2 ABI × 4 档 = 96 case**。

每个目标四个优化档，`build-exe` 后由 qemu-static 执行，全部 rc=0。覆盖到：

- 32 位 x86/ARM 与 64 位 aarch64/riscv64；
- mips/mipsel 与 mips64/mips64el（32/64 位、大/小端）；
- ppc64le、s390x、loongarch64；
- glibc 与 musl 两条 libc 路径；
- Debug 与三个 Release 档。

z 任务语义在以上目标上没有出现字节序、指针宽度或 ABI 差异。

`arm-linux-*eabihf` 的默认 CPU 是 Zig 的 ARMv6KZ 基线（VFP），不是 ARMv7；矩阵当前只测
目标默认 CPU，不扫 `-mcpu` 变体。

#### 3.1.1 默认矩阵之外的 Linux 目标

为控制运行时间，默认矩阵没有收录以下长尾目标；它们在 `a123e400` 上做了 ReleaseSafe
zprobe 的构建 + qemu-static 运行抽查，均 rc=0：

- `powerpc` / `powerpc64`（大端 32/64 位）；
- `riscv32`（嵌入式）；
- `armeb` / `aarch64_be`（大端 ARM）；
- `sparc64`（只有 `gnu`；musl 没有 sparc64 端口）。

这些组合不属于当前主流桌面/服务器目标；需要时再加独立的 `linux-extra` suite，避免默认
矩阵从 146 case 继续膨胀。

### 3.2 wasm

- `wasm32-wasi`：plain 与 zprobe 各四档，Node WASI 执行 rc=0。
- `wasm32-freestanding`：plain 与 zprobe 各四档，`build-exe` 通过；模块导出 `memory` 与 `_start`，
  没有 imports。未在裸 wasm 环境执行。
- zprobe 在 wasm 上通过，说明 `@spawn`/`@yield`/`@resume` 的 lowering 不依赖宿主 OS 或本地链接器路径。

### 3.3 Windows

`x86_64-windows-gnu`、`x86-windows-gnu`、`aarch64-windows-gnu` 四档全部构建通过；
PE 头分别为 AMD64、I386、ARM64，Subsystem 为 console。未做运行验证。

### 3.4 macOS

- `aarch64-macos`：四档构建通过；`LC_MAIN` 存在，arm64 产物有 ad-hoc `LC_CODE_SIGNATURE`。
- `x86_64-macos`：`ReleaseFast`/`ReleaseSmall` 构建通过且 `LC_MAIN` 存在；
  `Debug`/`ReleaseSafe` 在链接阶段 abort。详见 §4。

### 3.5 BPF

`bpfel-freestanding` 与 `bpfeb-freestanding`：

- `build-exe`：失败，报 `LLVM ERROR: unable to allocate function return #1`；上游 0.15.2 同样失败。
  带 `-fno-compiler-rt` 时进一步落到 `ld.lld: unsupported e_machine value: 247`。
- `build-obj`：plain 与 z-export 探针在 `ReleaseFast`/`ReleaseSmall` 都能生成 ELF64 eBPF 对象；
  z 探针的 `.text` 约 `0x368` 字节，能看到 `worker` 与 `probe` 符号及 `@yield` 展开的状态机。
- `Debug`/`ReleaseSafe` 的 z object 会报 `aggregate returns are not supported`，
  来自 `std.heap.FixedBufferAllocator` / `Allocator` 的聚合返回；这是 LLVM BPF 后端的限制，
  不是 z lowering 的问题。上游 plain `Debug` 也会因 `abort` builtin 失败。

## 4. x86_64-macos 回归

### 4.1 症状

最小复现：

```sh
./zig build-exe simple.zig -target x86_64-macos -O Debug
./zig build-exe simple.zig -target x86_64-macos -O ReleaseSafe
```

`simple.zig` 只需：

```zig
pub fn main() void {}
```

两者都在链接阶段 abort；编译器崩溃栈的关键帧是：

```text
link.MachO.Atom.x86_64.relaxTlv
  -> dev.check(.x86_64_backend)
  -> PanicSwitch.dispatch(...)
```

`-O ReleaseFast` / `-O ReleaseSmall` 可以通过。`-fsingle-threaded` 也能让 Debug/ReleaseSafe 通过。

### 4.2 代码路径

`dev.zig` 的 `llvm_only` 分类：

```text
work/zig-src/src/dev.zig:74    .x86_64_backend => false
work/zig-src/src/dev.zig:86    .macho_linker   => true
```

MachO 链接器的 x86_64 relaxation：

```text
work/zig-src/src/link/MachO/Atom.zig:751
    x86_64.relaxTlv(...)

work/zig-src/src/link/MachO/Atom.zig:854
    relaxGotLoad: dev.check(.x86_64_backend)

work/zig-src/src/link/MachO/Atom.zig:880
    relaxTlv: dev.check(.x86_64_backend)
```

也就是说，**保留 MachO 链接器是对的，但保留的链接器内部还有一条 x86_64 指令改写路径**：
TLV/GOT relocation 需要把 `mov` 改成 `lea`，这个改写用到了 x86_64 的反汇编器/编码器。
`dev.check(.x86_64_backend)` 把这条路径错误地归类成“需要自研 x86_64 codegen 后端”，
在 `llvm_only` 下于是变成运行时 panic。

这条路径不是完整的 x86_64 后端：它只导入
`arch/x86_64/{bits,encoder,Disassembler,Encoding}.zig`，不导入 `Mir.zig` / `CodeGen.zig` /
`Lower.zig` / `Emit.zig` 的代码生成逻辑。问题在于 feature 分类太粗，不是链接器缺失。

### 4.3 为什么只有 Debug/ReleaseSafe 触发

x86_64 Mach-O 的 TLV relocation 来自 threadlocal 变量。`std.debug` 里有：

```text
work/zig-src/lib/std/debug.zig:611
threadlocal var panic_stage: usize = 0;
```

Debug/ReleaseSafe 会引用 panic 路径，因此 `panic_stage` 的 threadlocal 存储进入二进制，
产生 `X86_64_RELOC_TLV`，走到 `relaxTlv`。ReleaseFast/ReleaseSmall 不引用这条 panic 路径，
没有 TLV relocation，所以不触发。`-fsingle-threaded` 把 threadlocal 降成非 TLV 形态，也绕开。

这不是“z 代码才有”的问题；`pub fn main() void {}` 同样复现。

### 4.4 上游对照

上游 `/usr/local/bin/zig`（0.15.2）对同样的 plain 探针：

```text
x86_64-macos Debug        PASS
x86_64-macos ReleaseSafe  PASS
x86_64-macos ReleaseFast  PASS
x86_64-macos ReleaseSmall PASS
aarch64-macos ReleaseSafe PASS
```

所以这是 fork 的裁剪回归，不是上游 Zig 的既有缺陷。

### 4.5 引入点

回归随 `bbde00b7`（“z-pass 后端瘦身：llvm_only Env + 静默 LLVM”）出现：该提交在
`llvm_only` 中关闭 `.x86_64_backend`，而 linker 分类仍走 `else => Env.full.supports(feature)`，
所以 `.macho_linker` 仍然启用；MachO 的 x86_64 指令改写路径因此失去它依赖的 feature。

`fc14b5ab`（“z-pass linker C：llvm_only 剔除自研链接器 + use_lld 跟随后端”）把
“保留 `.macho_linker`”从 fallback 改成显式分类，但没有补上这条依赖；回归至此固定下来。
上游的 `dev.check(.x86_64_backend)` 原意是“这条路径需要 x86_64 指令工具”，
在 `full` 构建里永远成立，所以之前没有暴露。

同类检查还在 `link/Elf/Atom.zig`（11 处）与 `link/Dwarf.zig`（2 处）。当前 `llvm_only`
下 ELF 链接器关闭，且 `Dwarf.init` 的 x86_64 `eh_frame` 只在 ELF 目标启用，所以这两处不会命中；
如果以后恢复自研 ELF 链接器，需要按同一原则重新分类，而不是重新打开 codegen 后端。

## 5. 修复方案调研（不引入 x86_64 后端）

约束：

- 继续只保留 LLVM codegen；
- 继续保留 MachO 链接器（ad-hoc 签名 + 增量）；
- 不重新引入 `arch/x86_64/Mir.zig`、`CodeGen.zig`、`Lower.zig`、`Emit.zig` 的自研后端；
- 尽量不扩大 `llvm_only` 的二进制体积。

### 5.1 推荐先做：把检查改成语义正确的 linker feature

改动只有两行：

```diff
--- a/work/zig-src/src/link/MachO/Atom.zig
+++ b/work/zig-src/src/link/MachO/Atom.zig
@@ -851,7 +851,7 @@ const x86_64 = struct {
     fn relaxGotLoad(self: Atom, code: []u8, rel: Relocation, macho_file: *MachO) ResolveError!void {
-        dev.check(.x86_64_backend);
+        dev.check(.macho_linker);
@@ -877,7 +877,7 @@ const x86_64 = struct {
     fn relaxTlv(code: []u8, t: *const std.Target) error{RelaxFail}!void {
-        dev.check(.x86_64_backend);
+        dev.check(.macho_linker);
```

理由：

- 这两个函数只被 MachO 链接器的 TLV/GOT relocation 路径调用；
- 它们需要的是 x86_64 指令解码/编码，不是 x86_64 codegen 后端；
- `llvm_only` 已经启用 `.macho_linker`，所以检查会通过；
- 如果某个构建连 MachO 链接器都没有，检查仍然保留，语义比 `.x86_64_backend` 更准确；
- 不需要新增 feature，不需要改 `dev.zig` 的分类断言。

需要实测的代价：

- 这会把 `arch/x86_64/encoder.zig`、`Disassembler.zig`、`Encoding.zig`、`encodings.zon`
  拉进 `llvm_only` 二进制。源码规模约 316 KiB（encoder 101 KiB + Disassembler 19 KiB +
  Encoding 35 KiB + encodings.zon 161 KiB），编译后预计在数百 KiB 级（需实测）；
  相比重新启用 x86_64 后端（仅 `CodeGen.zig` 就 11 MiB 源码，另有 Mir/Lower/Emit）小得多。
- 需要构建后检查 `nm`/`strings`，确认没有把 `arch.x86_64.Mir`、`CodeGen`、`Lower`、`Emit`
  的自研后端符号带进来；按 Zig 的惰性分析，预期只拉入指令表，不拉入代码生成。
  当前 `nm -C work/zig-src/build/stage3/bin/zig | grep arch.x86_64` 只看到 `abi` 与两个
  `link.MachO.Atom.x86_64.relax*` 函数，没有 `encoder`/`Disassembler` 符号；这也说明它们当前
  确实被裁掉了，改动后的增量就是这两个模块及其表。

验证：

1. 重建 stage3；
2. `x86_64-macos` plain + zprobe 的 Debug/ReleaseSafe 必须构建通过；
3. 有 macOS x86_64 机器时实际执行 plain/zprobe；本机只能用 `file`/`llvm-objdump` 检查 Mach-O 头；
4. 重跑 Linux/wasm/Windows/macOS aarch64 矩阵，确认没有其他变化；
5. 记录 stage3 二进制大小与 `nm` 结果，确认没有把完整 x86_64 后端带回来。

### 5.2 二进制最省：只实现 MOV → LEA 的小改写器

两种 relaxation 的本质都是同一条指令改写：

```text
mov  r64, [rip + disp32]   ->   lea  r64, [rip + disp32]
```

x86 编码里两者只差 opcode：`0x8B`（MOV r64, r/m64）改成 `0x8D`（LEA r64, m）。
ModRM、SIB、disp32、REX 前缀都不变，因此不需要完整的 encoder/Disassembler 表。

可以新增一个小的 `src/link/MachO/x86_64_relax.zig`（或放在 `Atom.zig` 内部）：

- 输入完整 `code` 与 `rel_offset`；
- 检查 `rel_offset` 前的可选 legacy prefix / REX；
- 要求 opcode 为 `0x8B`；
- 要求 ModRM 的 mod 不是 `0b11`（必须是内存操作数）；
- 把 opcode 改成 `0x8D`；
- 其他形状保持现有 `RelaxFailUnexpectedInstruction` / `RelaxFail` 诊断，不静默猜测。

优点：

- 不 import `arch/x86_64` 的 encoder/Disassembler，`llvm_only` 体积最小；
- 行为范围窄，容易写单测：6 字节无 REX、7 字节带 REX、带 SIB、带 prefix、寄存器形式应拒绝；
- 完全不需要 x86_64 codegen 后端。

风险：

- 这是把 ISA 知识复制到链接器里，必须用测试钉住允许的形状；
- 如果链接外部手写汇编/非 LLVM 对象，可能出现当前完整解码器能处理、而小改写器拒绝的形状；
  拒绝是安全的（链接失败），但不能静默改错；
- 需要确认 `rel_offset - 3` 这个现有起点假设是否对所有支持形状成立；建议改成传完整 code
  与 offset，由小改写器自己定位 opcode，而不是继续依赖固定负偏移。

如果“体积优先”高于“最小改动”，窄改写器比重分类更好；如果“先修回归、风险最小”，重分类更好。

### 5.3 备选：新增独立 feature

可以新增一个不叫 `_backend` 的 feature，例如 `x86_64_linker_relax` 或 `x86_64_codec`：

- `Env.full` / `Env.core` / `Env.llvm_only` 中设为 true；
- MachO 的两处 `dev.check` 改用它；
- 如果以后其他 linker（ELF/Dwarf）也要在无 codegen 后端的构建里使用指令改写，再按需启用。

这个方案语义最显式，但比重分类多改 `dev.zig`、分类断言和测试；当前只有 MachO 这一条活路径，
收益不如直接重分类。

### 5.4 不推荐的方案

| 方案 | 为什么不做 |
|---|---|
| 用 `ld64.lld` 替代 MachO 链接器 | `hasLldSupport` 明确排除 MachO；`-flld` 直接报 `using LLD to link macho files is unsupported`；还会丢 ad-hoc 签名和增量 |
| 重新启用 `.x86_64_backend` | 用户明确不希望；会带回 11 MiB 级 `CodeGen.zig` 及 Mir/Lower/Emit，违背瘦身目标 |
| 只让 `std.debug.panic_stage` 在 macOS 上不 threadlocal | 只绕过当前 TLV 触发点；用户 TLS、GOT load 仍会走到同一条被裁掉的路径 |
| 只依赖 `-fsingle-threaded` / ReleaseFast / ReleaseSmall | 是 workaround，不是修复；改变语义或优化档，不能算 x86_64-macos 能力恢复 |
| 让 LLVM 直接发 `lea` 而不发需要 relaxation 的 `mov` | 只覆盖本编译器生成的代码；外部对象/汇编仍需要链接器处理，不能作为通用修复 |

### 5.5 推荐顺序

1. **先落 linker-feature 重分类**：两行 feature 分类修正，风险最低，先恢复 x86_64-macos 的 Debug/ReleaseSafe。
2. **测量体积**：如果 `llvm_only` 二进制增长可接受，就停在这里；如果不可接受，再做窄改写器。
3. **窄改写器作为体积优化**：用独立小改写器替换完整 encoder/Disassembler，补单测和外部对象回归。
4. **独立 feature 只在需要多个 linker 共享指令改写时再做**，不要为两行检查提前造 feature。

## 6. 验证计划（供实施者）

### 6.1 最小回归

```sh
# 只跑这次回归相关的四个 case（Debug/ReleaseSafe × plain/zprobe）
./work/tools/check-cross-targets.sh --suite macos --filter macos_x86_64 --modes Debug,ReleaseSafe
```

修复后四个 case 都必须 PASS；脚本会自己完成 `build-exe`、`file` 检查和
`LC_MAIN`/arm64 `LC_CODE_SIGNATURE` 检查。失败时会在 `work/log/run-cross-*` 留下完整
命令、编译日志和产物路径。

### 6.2 矩阵回归

> 脚本自验（2026-10-27，stage3 `a123e400…`）：全矩阵 146 case 得到 **142 PASS + 4 个预期的
> x86_64-macos Debug/ReleaseSafe CRASH**，其余 suite 全绿；新增的 mips64/mips64el、
> powerpc64le、s390x、loongarch64 共 40 case 全部 PASS。修复后以 **146/146** 为准。

```sh
# 日常快速门：ReleaseSafe，46 个 case
./work/tools/check-cross-targets.sh --quick

# 只跑某个 suite 或某个 case 子串
./work/tools/check-cross-targets.sh --suite linux --quick -j8
./work/tools/check-cross-targets.sh --suite wasm --quick
./work/tools/check-cross-targets.sh --suite bpf

# 全矩阵：146 个 case，Linux 四档 + wasm/Windows/macOS/BPF
./work/tools/check-cross-targets.sh -j4
```

脚本默认要求 stage3 与当前源码 fingerprint 一致；改完源码后先 `./work/build.sh`，
或在只做代码阅读/旧产物复验时显式加 `--allow-stale`。

### 6.3 体积与符号

```sh
ls -l work/zig-src/build/stage3/bin/zig
nm -C work/zig-src/build/stage3/bin/zig | grep -i 'arch.x86_64' | head
```

期望：出现指令编码/解码相关符号可以接受；不应出现
`arch.x86_64.CodeGen`、`arch.x86_64.Mir` 的代码生成入口，或明显的大块后端符号。

### 6.4 建议新增的钉子

- 一个 `tests-probe/` 级别的跨目标构建脚本（或 `work/tools/` 工具）：
  x86_64-macos 的 plain/zprobe Debug/ReleaseSafe 构建必须是绿；
- 一个 `x86_64-macos` 的 TLV 形状（显式 `threadlocal var`）构建钉子，
  防止只测无 TLS 的程序再次漏掉；
- 如果采用窄改写器，给 MOV→LEA 改写器加单元测试：REX/no-REX、SIB、prefix、寄存器形式拒绝。

## 7. 边界与诚实说明

- macOS 与 Windows 只验证了构建，没有实际运行；macOS x86_64 的“已修复”最终必须在真机/CI 上执行一次。
- BPF 没有 loader/runner，只有对象文件面验证；`build-exe` 的失败是上游 LLD 限制，不是本 fork 的回归。
- 交叉矩阵是经验覆盖，不是“任意合法程序”的证明。
- 本文没有实施任何修复；重分类/窄改写器的代码 diff 是待验证提案，不是已落地状态。
- 测试时仓库 HEAD 为 `8537fa5e`，stage3 为 `0233bea0…`；后续构建/提交可能改变行号与二进制指纹。

## 8. 参考锚点

| 主题 | 锚点 |
|---|---|
| `llvm_only` 的 backend/linker 分类 | `work/zig-src/src/dev.zig:64-97` |
| MachO 的 x86_64 relax | `work/zig-src/src/link/MachO/Atom.zig:751, 854, 880` |
| 上游 linker 的同类检查 | `work/zig-src/src/link/Elf/Atom.zig:958, 1073, 1255, …` |
| Dwarf 的 x86_64 eh_frame 检查 | `work/zig-src/src/link/Dwarf.zig:104, 4832` |
| `panic_stage` threadlocal | `work/zig-src/lib/std/debug.zig:611` |
| 引入回归的提交 | `bbde00b7`（关闭 x86_64_backend）＋ `fc14b5ab`（显式保留 MachO） |
| 保留 MachO 的设计理由 | `docs/sessions/2026-09-07-zlower-code-review.md` §12.6 |
| eBPF 目标覆盖注记 | 同上 §12.10 |
| 探针源码 | `work/tools/cross-target-probes/{plain,zprobe,zprobe_bpf}.zig` |
| WASI 运行器 | `work/tools/cross-target-probes/run-wasi.js` |
| 一键矩阵 | `work/tools/check-cross-targets.sh` |
