# `.sframe` 链接失败归因复查：报错来自 stub ELF linker，不是 LLD

> 日期：2026-10-27（Ubuntu 24.04 + gcc 14.2 + binutils 2.42）；复查：2026-11-04
> （Arch Linux，gcc 16、glibc 2.44、binutils 2.47、LLVM 20）
> 触发问题：native target 时 Arch Linux + gcc 16 的 `crt*.o` 报「某个 section 无法处理」
> 结论：**该报错由 stub ELF linker 发出，它不处理 `R_X86_64_PC64`；LLD 没有
> SFrame 的专门处理，但能链接这类对象，不报错。** 现行 stage3 使用 `.llvm_only`，
> stub ELF linker 在编译期被排除；`work/build.sh` 的显式 target 现在针对的是 glibc
> 版本与 C23 符号，不是链接器。

## 1. 结论先行

| 问题 | 答案 |
|---|---|
| LLD 怎么处理 `.sframe`？ | 没有针对 SFrame 的专门处理，按普通节搬运；`R_X86_64_PC64` 按 `S + A - P` 应用。默认保留，`--gc-sections` 下因无引用被回收，两种都不报错 |
| 这条报错是谁发的？ | `src/link/Elf/Atom.zig` 的 `reportUnhandledRelocError`，即 stub ELF linker |
| stub linker 为什么不处理？ | 它的 x86_64 `scanReloc` 没有 `.PC64` 分支，落到 `else => reportUnhandledRelocError` |
| 现在还会触发吗？ | stage3 使用 `.llvm_only`，`.elf_linker` 为 `false`，`Config.use_lld` 在 LLVM 后端下选 LLD；stub ELF linker 不在可达路径上 |
| 保留或回收 `.sframe` 安全吗？ | 安全。它只加速栈回溯，`.eh_frame`/`.eh_frame_hdr` 仍在，profiler 的 fallback 不受影响 |
| `build.sh` 的显式 target 还有用吗？ | 有用，但理由不同：glibc 2.44 高于 zig 自带的 2.42，native 推断会选系统 crt；显式 target 让 zig 用自带 csu。另需避开 gcc 16 + glibc 2.44 头文件对 `strtol` 的 C23 重定向 |

## 2. 真实错误与根因

2026-08-14 的构建报错是：

```
fatal linker error: unhandled relocation type R_X86_64_PC64
note 指向 /usr/lib/gcc/.../crt1.o:.sframe
```

最小复现是 `zig build-exe t.zig -lc`（native）：`-lc` 让 native 推断去用系统 glibc 的
`crt1.o`，而 gcc 15+ 在这个文件里放了 `.sframe`（SFrame 硬件栈回溯格式）。Arch 的 `crt1.o`
中，`.rela.sframe` 恰好有 3 条该重定位：

```
Relocation section '.rela.sframe' at offset 0x450 contains 3 entries:
  Offset          Info           Type            Sym. Value  Sym. Name + Addend
00000000001c  000100000018 R_X86_64_PC64     0000000000000000 .text + 0
00000000002c  000100000018 R_X86_64_PC64     0000000000000000 .text + 30
00000000003c  000100000018 R_X86_64_PC64     0000000000000000 .text + 40
```

两条依据决定了归因：

1. **报错措辞只属于 stub ELF linker。** `src/link/Elf/Atom.zig` 的
   `reportUnhandledRelocError` 是仓库里唯一产生 `fatal linker error: unhandled relocation type`
   完整措辞的地方。这次失败里，x86_64 的 `scanReloc` 默认分支调用它；该分支的 arm 覆盖
   `.PC32`、GOT/PLT、TLS 等，没有 `.PC64`。
2. **LLD 能处理这条重定位。** 2026-11-04 的复查中，`ld.lld -r` 保留 `.sframe` 与
   `.rela.sframe`；完整链接后 `.rela.sframe` 消失，`.sframe` 中三个 8 字节字段的值等于
   `S(.text) + A - P`，链接成功。`strings ld.lld | grep -c R_X86_64_PC64` = 0 只说明该名字
   没有进诊断字符串，不能推出 LLD 不处理这个类型。

`.sframe` 在链接产物里消失只发生在 `--gc-sections` 下：不加 GC 时 LLD 原样保留；加上 GC
后，`.sframe` 没有被任何存活节引用，因而被回收。Zig 的 Release 优化模式会传
`--gc-sections`，Debug 不传。

**取证注意**：`readelf -S` 里 `.sframe` 的 section type 是 `0x6ffffff4`
（`SHT_GNU_SFRAME`）；`0x6474e554` 是 program header 的 `PT_GNU_SFRAME`。用错值会得到
「没有 `.sframe`」的假阴性。

## 3. 现在为什么不会再触发

stage3 的 `dev.env` 是 `.llvm_only`。`src/dev.zig` 的 `Env.supports(.llvm_only, .elf_linker)`
返回 `false`；`src/link.zig` 里 `File` 的各入口（`makeWritable`、`updateNav` 等）调用
`dev.check(tag.devFeature())`，该功能关闭时 `dev.check` 的返回类型为 `noreturn`。链接方式
的选择在 `src/Compilation/Config.zig` 的 `use_lld`：LLVM 后端下直接选 LLD。两项条件合起来，
stage3 编译用户程序不会进入 stub ELF linker。

现行 stage3 上的复测结果：

| 命令 | 结果 |
|---|---|
| `./zig build-exe h.zig -lc`（native） | exit 0；Debug 输出保留系统 `crt1.o` 带来的 `.sframe` |
| 同上，`-O ReleaseFast` | exit 0；`--gc-sections` 回收 `.sframe` |
| `./zig build-exe h.zig -lc -target x86_64-linux-gnu.2.39` | exit 0；输出没有 `.sframe`（使用 zig 自带 csu） |

## 4. 实测矩阵

| 测试 | 结果 |
|---|---|
| Arch `/usr/lib/crt1.o` → GNU ld 2.47 `-r` | exit 0，`.sframe` 保留 |
| 同上 → LLVM 20 `ld.lld -r` | exit 0，`.sframe` 与 `.rela.sframe` 都保留 |
| 同上 → `ld.lld` 完整链接（不加 `--gc-sections`） | exit 0，`.sframe` 保留，`.rela.sframe` 消失，PC64 字段按 `S + A - P` 落位 |
| 同上 → `ld.lld --gc-sections` | exit 0，`.sframe` 被回收 |
| stage3 `zig build-exe h.zig -lc`（native，Debug） | exit 0，输出保留 `.sframe` |
| stage3 同上，`-O ReleaseFast` | exit 0，输出无 `.sframe` |
| stage3 `zig build-exe h.zig -lc -target x86_64-linux-gnu.2.39` | exit 0，输出无 `.sframe` |

对照：binutils 2.42 对同一输入打印 `error in crt1_arch.o(.sframe); no .sframe will be created`，
2.47 不再打印。这是系统 GNU ld 的版本差异，不是 LLD 或 stub linker 的行为。

## 5. 自举链的后端裁剪

`--full` 的三段各用不同 `dev` 环境，理解 `--full` 的行为要先区分它们：

| 阶段 | `dev` 环境 | 来源 | 保留的能力 |
|---|---|---|---|
| zig1（wasm → C） | `.bootstrap` | `build.zig` 的 `addWasiUpdateStep` 硬编码 | 仅 6 项：`build_exe_command`、`build_obj_command`、`ast_gen`、`sema`、`c_backend`、`c_linker` |
| zig2 | `.core` | `stage1/config.zig.in` → cmake 生成 `config.zig` | 全部后端与 linker；去掉 `cc`/`translate-c`/`fmt`/`jit` 等 CLI 命令与 `network_listen`、`win32_resource` |
| zig3 | `.llvm_only` | `build.zig` 的 `-Ddev` 默认值（`CMakeLists.txt` 只在 `ZIG_STAGE3_DEV_ENV` 被显式覆盖时传 `-Ddev`） | LLVM backend + LLD + MachO linker；其余后端与原生 linker 在编译期被排除 |

裁剪发生在 zig3；zig2 是 `.core`，保留全部后端与 linker，因为它是构建 stage3 的驱动。
对 stage3 的链接，`src/Compilation/Config.zig` 的 `use_lld` 在 LLVM 后端下仍选 LLD；
`work/build.sh` 在 gcc 主版本 ≥ 16 时改用显式 target，使用自带 csu（无 `.sframe`）。
这两条路径都不依赖 stub ELF linker。

`--full` 里还有**不受 `dev` 环境管辖的部分**：11 个 C/C++ 文件由系统 `gcc` + `cmake` 编译
链接（`work/build.sh` 的 `JOBS` 注释称其为 “the make/gcc half”）。这部分使用系统 gcc 与系统
`ld`/crt，在 Arch 上新 binutils 能处理 `.sframe`；失败发生在 zig 自己执行的链接阶段。

`.llvm_only` 的白名单里，`macho_linker` 是唯一保留的原生 linker。保留理由是 ad-hoc 签名与
增量模式（`src/dev.zig` 的 `llvm_only` 注释）；同时 `src/target.zig` 的 `hasLldSupport` 只认
`.elf`/`.coff`/`.wasm`，LLD 不是 MachO 的替代品。

`-DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39 -DZIG_TARGET_MCPU=x86_64` 由 `work/build.sh` 在
gcc 主版本 ≥ 16 时传给 cmake，再由 cmake 写进 `build/stage3.args`（`-Dtarget=` 与 `-Dcpu=`）。
作用点是**让 stage3 这个编译器二进制按显式 target 构建**，从而在构建它自己时使用 zig
自带的 glibc csu，而不是 native 推断出的系统 `crt1.o`。自带 csu 由 `src/libs/glibc.zig` 的
`buildCrtFile` 从 `lib/libc/glibc/sysdeps/x86_64/start.S`（2.33 及更早用 `start-2.33.S`）
汇编得到，产物不带 `.sframe`。target triple 不在 `config.h` 里，只出现在 stage3 的构建
参数中。

## 6. 错误措辞的分层判据

| 错误措辞 | 指向的层 |
|---|---|
| `fatal linker error: unhandled relocation type ...` | stub ELF linker（`reportUnhandledRelocError`）。检查是否重新启用了 `.elf_linker` |
| `error in <file>(.sframe); no .sframe will be created` | 旧版系统 GNU ld（binutils 2.42 会打印，2.47 不再打印），问题在 make/gcc 这一部分 |
| `unknown section type` / `unsupported ... relocation type` | LLD 的节与重定位诊断；当前 LLD 20 对本文输入不产生这类错误 |

三者指向完全不同的层，不能互相替代。

## 7. 证据边界

- 2026-11-04 的复查验证了 stage3 编译用户程序的原始失败场景，没有重新运行 `build.sh --full`。
  当前 stage3 由增量路径构建；`--full` 的结论依据是上面的 target 选择逻辑与实测的 LLD
  行为，不是一次完整的自举运行。
- 没有重新启用 stub ELF linker。重新启用需要让 stage3 的 `dev` 包含 `.elf_linker`，且链接方式
  不选择 LLD；成本高于本次问题。代码依据是 `scanReloc` 的 arm 列表与
  `reportUnhandledRelocError` 的调用点。
- LLD 行为在 LLVM 20.1.8 上实测；其他版本未逐一验证。GNU ld 2.42 的对照未在本次复查中重新运行。

## 8. 复现命令

```sh
# 取真实 crt1.o（base 镜像自带 glibc，不需要 gcc）
docker pull archlinux:latest
docker run --rm archlinux:latest cat /usr/lib/crt1.o > crt1_arch.o

# 一个空程序，供下面的 stage3 命令使用
printf 'pub fn main() void {}\n' > h.zig

# 查看 SFrame 的真实形状
readelf -S crt1_arch.o | grep -E 'sframe|Name'
readelf -r crt1_arch.o | sed -n '/.rela.sframe/,/^$/p'

# LLD：-r 保留节与重定位；完整链接应用 PC64；--gc-sections 回收节
ld.lld -r crt1_arch.o -o crt1_out.o
ld.lld -o crt1_exe crt1_arch.o -e 0 --unresolved-symbols=ignore-all
ld.lld -o crt1_gc crt1_arch.o -e 0 --unresolved-symbols=ignore-all --gc-sections

# 对照：旧 GNU ld 会打印 "error in ...(.sframe); no .sframe will be created"，新版本不再打印
ld -r crt1_arch.o -o gnu_out.o

# 原始失败命令；现行 stage3 期望 exit 0
./zig build-exe h.zig -lc
./zig build-exe h.zig -lc -target x86_64-linux-gnu.2.39
```

## 9. 参考锚点

| 位置 | 内容 |
|---|---|
| `src/link/Elf/Atom.zig` 的 `reportUnhandledRelocError` | `fatal linker error: unhandled relocation type` 的唯一来源 |
| `src/link/Elf/Atom.zig` 的 `x86_64.scanReloc` | 没有 `.PC64` 分支，默认分支报告未处理重定位 |
| `src/Compilation/Config.zig` 的 `use_lld` | LLVM 后端下 `use_lld` 为 true；为 false 时才使用原生 linker |
| `src/link.zig` 的 `File.makeWritable` 等 | `dev.check(tag.devFeature())` 的编译期检查 |
| `src/dev.zig` 的 `Env.bootstrap` / `Env.llvm_only` | zig1 的 6 项白名单；stage3 的后端与 linker 白名单 |
| `src/target.zig` 的 `hasLldSupport` | 只认 `.elf`/`.coff`/`.wasm`，故 MachO 保留原生 linker |
| `src/libs/glibc.zig` 的 `buildCrtFile` / `start_asm_path` | 自带 glibc csu 的编译入口 |
| `build.zig` 的 `dev_env` 与 `addWasiUpdateStep` | `dev` 选项的默认值；zig1 的 `.bootstrap` |
| `work/build.sh` 的 target 选择 | gcc 主版本 ≥ 16 时选 `x86_64-linux-gnu.2.39` |
| `docs/discussions/2026-10-27-cross-compile-probe-and-macho-x86_64.md` | 同一时期 MachO 侧的 feature gate 错分类修复 |
