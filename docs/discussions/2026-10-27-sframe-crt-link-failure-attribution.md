# 坑14 归因复查：`.sframe` 链接失败是 stub ELF linker，不是 LLD

> 日期：2026-10-27（家，Ubuntu 24.04 + GCC 14.2 + binutils 2.42）
> 触发问题：native target 时 Arch Linux + GCC 16 上 `crt*.o` 的「某个 section 无法处理」错误
> 结论：**不是 LLD 不支持 section，是当年的 stub ELF linker 不支持 `R_X86_64_PC64`；该路径在
> `llvm_only` 架构下已不可达。** `work/build.sh` 里那句归因需要改写。

## 1. 结论先行

| 问题 | 答案 |
|---|---|
| LLD 不认识 `.sframe` 这个 section 吗？ | 不认识，但**不报错** —— 静默丢弃（连同重定位），产物里没有 `.sframe` |
| 当年那个错误是 LLD 报的吗？ | **不是**。措辞来自 `src/link/Elf/Atom.zig` 的 `reportUnhandledRelocError` |
| 那是什么不认识？ | **`R_X86_64_PC64`（type 24）这个重定位类型**，它恰好住在 `.sframe` 里 |
| 现在还会踩吗？ | **不会**。`llvm_only` 把 `.elf_linker` 裁成 `false`，`link.zig:652` 那条路不可达 |
| 丢弃 `.sframe` 安全吗？ | 安全。它只加速栈回溯，`.eh_frame`/`.eh_frame_hdr` 仍在，profiler fallback 无损 |
| `build.sh` 的对策还有用吗？ | 有用，但理由**换了**：不是绕链接器，是绕 glibc 版本推断（Zig 上限 2.42，Arch 是 2.44） |

## 2. 真实错误与根因

`git show f96b084f`（"坑14"，2026-08-14）在 `docs/progress.md` 记下的原文：

```
fatal linker error: unhandled relocation type R_X86_64_PC64
note 指向 /usr/lib/gcc/.../crt1.o:.sframe
```

最小复现当时是 `zig build-exe t.zig -lc`（native）—— `-lc` 让 native 推断去用系统 glibc
的 `crt1.o`，而 gcc 15+ 在这个文件里放了一个 `.sframe`（SFrame 硬件栈回溯格式）。

真实的 Arch `crt1.o` 里，`.rela.sframe` 恰好有 3 条该重定位：

```
Relocation section '.rela.sframe' at offset 0x450 contains 3 entries:
  Offset          Info           Type            Sym. Value  Sym. Name + Addend
00000000001c  000100000018 R_X86_64_PC64     0000000000000000 .text + 0
00000000002c  000100000018 R_X86_64_PC64     0000000000000000 .text + 30
00000000003c  000100000018 R_X86_64_PC64     0000000000000000 .text + 40
```

两个事实决定了它为什么当时炸：

1. **报错措辞属于 Zig 自己的 stub linker。** `src/link/Elf/Atom.zig:522` 的
   `reportUnhandledRelocError` 是唯一产生 `fatal linker error: unhandled relocation type` 的地方；
   LLD 的措辞是 `unknown relocation type`。
2. **LLD 二进制里根本没有这个符号名。** `strings ld.lld | grep -c R_X86_64_PC64` = **0**；
   它虽然定义在 `include/llvm/BinaryFormat/ELFRelocs/x86_64.def` 里（`ELF_RELOC(R_X86_64_PC64, 24)`），
   但没有进 LLD 的 x86_64 处理表。

也就是说：`R_X86_64_PC64` 是 SFrame 专用的「指向代码的 PC 相对 64 位引用」，SFrame 之外无人使用，
所以 LLD 不需要它；而 stub linker 遇到不认识的类型必须响亮失败，于是报错。

## 3. 现在为什么踩不到

两条原因叠加，缺一不可。

**其一，linker 换了。** `dev.zig` 的 `llvm_only` 让 `.elf_linker => false`，而 `src/link.zig:652`
是 stub linker 的唯一入口（`switch (base.tag) { .elf => ... dev.check(.elf_linker) ... }`）。
`llvm_only` 下它编译期不可达 —— `-Ddev=llvm_only` 与 `-Denable-llvm` 成对时是构建期错误而非运行期 panic。

**其二，LLD 的处理方式是丢弃而不是失败。** 实测（Arch 容器 + LLVM 20 的 `ld.lld`）：

| 输入 | 结果 |
|---|---|
| Arch 真实 `crt1.o` → `ld.lld -r` | **exit 0**，`.sframe` **保留**（`SHT_GNU_SFRAME = 0x6ffffff4`） |
| 同上 → 完整可执行链接 | **exit 0**，产物里**没有** `.sframe`，`.eh_frame_hdr`/`.eh_frame` **保留** |
| 真的未知 section type（`0x6ffffffe`） | exit 0，不报错 |

丢弃是安全的：SFrame 是栈回溯的**加速格式**，`.eh_frame` 才是 fallback 的通用格式。丢了
`.sframe` 只损失 profiler 的便利，不影响异常、不影响运行。

**一个容易踩的探针陷阱**：`0x6474e554` 是 **`PT_GNU_SFRAME`（Program header 类型）**，
section 类型是 **`0x6ffffff4`（`SHT_GNU_SFRAME`，GNU 保留区间，紧邻 `SHT_GNU_ATTRIBUTES`）**。
第一版探针用错成 `PT_` 值、内容全零，LLD 宽容跳过，于是得到「没复现」的假阴性。
必须拿真实 `crt1.o` 才看得见真相。

## 4. 实测矩阵（2026-10-27，`archlinux:latest`）

容器实测环境：binutils **2.47**、glibc **2.44.0**、无 gcc（不需要）。stage3 以绑定挂载方式进入，
并补挂 Ubuntu 侧的 LLVM 20 运行库（stage3 动态依赖 `libclang-cpp.so.20.1`）。

| 测试 | 结果 |
|---|---|
| Arch `crt1.o` → Arch GNU ld 2.47 `-r` | exit 0，**无报错**（新版 binutils 认识 SFrame） |
| Arch `crt1.o` → 本机 GNU ld 2.42 `-r` | exit 0，但输出 `error in crt1_arch.o(.sframe); no .sframe will be created`（旧的才不认） |
| Arch `crt1.o` → LLVM 20 `ld.lld -r` | exit 0，`.sframe` 保留 |
| Arch `crt1.o` → LLVM 20 `ld.lld`（完整链接） | exit 0 |
| stage3 `zig build-exe hello.zig`（native） | **exit 0** |
| stage3 `zig cc hello.c`（native） | **exit 0** + `warning: zig cannot build new glibc version 2.44.0; providing instead 2.42.0` |
| stage3 `zig build-exe hello.zig -target x86_64-linux-gnu` | exit 0 |
| **stage3 `zig build-exe h.zig -lc`（坑14 的精确姿势）** | **exit 0** |
| 同上 + `-target x86_64-linux-gnu` | exit 0 |

结论：**坑14 的原始触发姿势在现行 stage3 上不再失败。**

## 5. bootstrap 的后端裁剪现状

问题的另一半是「`build.sh --full` 自举时，能否先裁掉 codegen/linker 后端」。答案是**已经裁了**，
但三段各用不同环境，这是理解 `--full` 行为的前提：

| 阶段 | `dev` 环境 | 来源 | 保留下来的 feature |
|---|---|---|---|
| zig1（wasm → C） | `.bootstrap` | `build.zig:733` 硬编码 | 仅 6 个：`build_exe_command`/`build_obj_command`/`ast_gen`/`sema`/`c_backend`/`c_linker` |
| zig2 | `dev_env` | `build.zig:240`，默认 `.llvm_only` | LLVM backend + LLD + MachO linker |
| zig3 | `dev_env` | 同上 | 同上 |

`.bootstrap` 的定义（`dev.zig` 的 `Env.bootstrap` 分支）是一个 6 项白名单，其余全部 `false` ——
zig1 只负责把源码译成 C，所以只需要 C 后端与 C linker。`.llvm_only` 的白名单里，
`macho_linker` 是唯一保留的原生 linker：LLD 不支持 MachO（`target.zig` 的 `hasLldSupport`
只认 `.elf/.coff/.wasm`），`-flld` + macho 直接报 `using LLD to link macho files is unsupported`，
交叉编译时又拿不到系统 `ld64`，所以它没有替代品。

`--full` 里还有**不受 `dev` 环境管辖的一半**：那 11 个 C/C++ 文件由系统 `gcc` + `cmake` 编译链接
（`build.sh:103` 的注释：「the make/gcc half」）。这一半走的是系统 gcc 与系统 `ld`/crt，因此
在 Arch 上新 binutils 完全能处理 `.sframe`；当年炸的是**zig 自己链接**的那一侧，不是这一半。

`-DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39 -DZIG_TARGET_MCPU=x86_64` 经由 cmake 写进
`config.h`，作用点是**让 zig2/zig3 的默认 target 变成显式声明**，于是它们用自带 glibc csu
（`lib/libc/glibc/csu/crt1.o`，无 `.sframe`）而不是 native 推断出来的系统 `crt1.o`。

## 6. 明天在 Arch 上的验证清单

在 Arch 主机（GCC 16、glibc 2.44）上，按顺序做：

1. **先取证再构建**，把真实 `crt1.o` 的 SFrame 形状留档：
   ```sh
   readelf -S /usr/lib/crt1.o | grep -E 'sframe|Name'
   readelf -r /usr/lib/crt1.o | sed -n '/.rela.sframe/,/^$/p'
   ld --version | head -1   # 期望 2.4x
   ```
   期望：`.sframe` 的 type 显示为 `LOOS+0xffffff4`（即 `0x6ffffff4`），`.rela.sframe` 里是
   `R_X86_64_PC64`。若 section type 是 `0x6474e554` 那说明看的是 program header，不是 section。

2. **不需要照搬我的容器流程**：在 Arch 上直接 `./work/build.sh --full` 即可，`gcc -dumpversion`
   ≥ 16 会让 `build.sh` 自动选中显式子 target。

3. **构建后核对两件事**：
   ```sh
   cat work/zig-src/build/stage3/.source-stamp     # 应与家侧构件指纹一致（若源码树一致）
   work/zig-src/build/stage3/bin/zig build-exe <某测试> -lc   # 坑14 的精确姿势，期望 exit 0
   ```
   第二条是关键回归：它在 2026-08-14 会报 `unhandled relocation type R_X86_64_PC64`。

4. **如果 `--full` 仍然失败**，错误措辞是第一判据：
   - `fatal linker error: unhandled relocation type ...` ⇒ 走回了 stub ELF linker，
     检查 `-Ddev` 是否被显式传成 `full`（`build.sh` 的 `CMAKE_TARGET_ARGS` 与 `config.h` 是否一致）
   - `error in <file>(.sframe)` ⇒ 是**系统 GNU ld**（版本 < 2.41）在报，问题在 make/gcc 那一半
   - `unknown relocation type` / `unknown section type` ⇒ 才是 LLD 在报
   三者指向完全不同的层，别混。

5. 顺带确认 glibc 上限提示是否出现：`warning: zig cannot build new glibc version 2.44.0;
   providing instead 2.42.0`。这句是**预期**的，不是失败。

## 7. 诚实边界

- 我**没有**在 Arch 上真跑 `build.sh --full`（本机是 Ubuntu 24.04、GCC 14.2，且
  `--full` 需要 LLVM 20 + cmake 的完整自举链）。容器里只验证了「stage3 编译用户程序」这一侧。
  所以「`--full` 会绿」是**推断**，明天那一跑才是证据。
- 我没有验证 stub ELF linker（`.elf_linker = true`）重新打开后是否仍炸在 `R_X86_64_PC64` ——
  那条路现在不可达，实测需要一条非 `llvm_only` 的自举链，成本高于本次问题的价值。代码依据是
  `reportUnhandledRelocError` 的调用点与 `dev.check(.elf_linker)` 的门，两处都读过了。
- 我**没有**取证当年（2026-08-14）`docs/progress.md` 之外是否还有更完整的日志；该提交的
  message 很短，`progress.md` 的「坑 14」段是目前最详的原始记录。
- 容器里 stage3 的运行库是从 Ubuntu 侧 `cp -L` 解引用复制过去的（18 个 .so，剔除了
  `libc.so.6` 与 `ld-linux` 让容器用 Arch 自己的 glibc），这个手工步骤如果将来复用，应固化成脚本。

## 8. 复现命令（家侧已跑过）

```sh
# 拿真实 crt1.o（不需要装 gcc，base 镜像自带 glibc）
docker pull archlinux:latest
docker run --rm archlinux:latest cat /usr/lib/crt1.o > crt1_arch.o

# 看 SFrame 的真实形状
readelf -S crt1_arch.o | grep -E 'sframe|Name'
readelf -r crt1_arch.o | sed -n '/.rela.sframe/,/^$/p'

# LLD 的反应：保留 section、不报错
/usr/lib/llvm-20/bin/ld.lld -r crt1_arch.o -o crt1_out.o

# 对照：旧 GNU ld 才不认识
ld -r crt1_arch.o -o gnu_out.o     # binutils 2.42 会打印 "no .sframe will be created"

# 坑14 的精确姿势（stage3 在 Arch 容器里，需挂 LLVM 20 运行库）
zig build-exe h.zig -lc            # 期望 exit 0；2026-08-14 会报 R_X86_64_PC64
```

## 9. 参考锚点

| 位置 | 内容 |
|---|---|
| `src/link/Elf/Atom.zig:522` | `reportUnhandledRelocError`，那句 `fatal linker error` 的唯一来源 |
| `src/link.zig:652` | `dev.check(.elf_linker)`，stub linker 的唯一入口 |
| `src/dev.zig` 的 `Env.bootstrap` 分支 | zig1 的 6 项白名单 |
| `src/dev.zig` 的 `Env.llvm_only` 分支 | `.llvm_backend` + `.lld_linker` + `.macho_linker` 保留，其余 `false` |
| `build.zig:240` / `build.zig:733` | zig2/zig3 用 `dev_env`，zig1 硬编码 `.bootstrap` |
| `src/target.zig` 的 `hasLldSupport` | 只认 `.elf/.coff/.wasm`，故 MachO 必须保留原生 linker |
| `docs/progress.md` 的「坑 14」段 | 2026-08-14 的原始记录（错误原文、根因、解法、最小复现） |
| `docs/discussions/2026-10-27-cross-compile-probe-and-macho-x86_64.md` | 同一时期 MachO 侧的 feature 门错分类修复 |
