# z-pass 后端瘦身（2026-09-04，LLVM-only）

> 目标：stage3 只保留 LLVM 后端；其他后端代码保留，触发点优雅屏蔽；diff 最小化。
> 状态：已实施 + 验证通过（stage3 `0.15.2+ztask.d1561d1ed`，llvm_only）。

## 1. 用户构建链理解验证（逐条）

| 用户理解 | 验证结论 |
|---|---|
| zig1.wasm 是上游直接提供的种子 | ✅ 对（`stage1/zig1.wasm`，Aug14，2.9MB，未动） |
| wasm2c 转 C → GCC release 得 zig1（只支持 C backend） | ✅ 基本对（zig1 = 上游 stage1，`-ofmt=c` 是它的唯一输出；与我们的源码无关） |
| zig1 编译 work/zig-src 得 zig2.c | ✅ 对（`BUILD_ZIG2_ARGS: build-exe -ofmt=c -OReleaseSmall -Mroot=src/main.zig`） |
| GCC 编译 zig2.c + zigcpp（LLVM 桥接）得 zig2 | ✅ 对（`add_executable(zig2 zig2.c compiler_rt.c)` + link zigcpp） |
| **zig2 只支持 LLVM，其他一律毙掉** | ⚠️ **修正：zig2 保持 full（全部后端）**。zig2.c 生成时不走 build.zig（zig1 直接 `-Mroot` 编译），`build_options` 来自 cmake 的 config.zig（无 dev 声明 → `.full`）。保持 full 是刻意的 bootstrap 安全选择（见 §3） |
| zig2 Debug 编译源码得 stage3（LLVM，动态链 llvm20/lld20） | ✅ 对（`zig2 build --prefix stage3`，ZIG_SHARED_LLVM=on，llvm-config 找共享库） |
| 瘦身后编译更快、运行更快、体积几十兆 | ⚠️ 部分修正：stage3 Debug 511MB→346MB（-32%），构建 2m54s（平时 Sema 级改动约 5m）；Release zig2 本来就只有 65MB。Debug 符号是大头，几十兆要等 Release+strip |

## 2. 关键发现：官方预留的瘦身钩子（`src/dev.zig` Env）

上游早有"单后端编译器"机制（`only-c` 先例）：`build.zig -Ddev=` 注入
`build_options.dev` → `dev.env` → 全源码的 `dev.check(feature)` /
`if (supports(...)) T else noreturn` 在**编译期**排除后端代码。
`bootstrap`（仅 C）/ `core`（zig2）/ `full`（stage3）是现成三档。
瘦身 = **加一档，不动任何 switch**（唯一的 `switch(dev.env)` 在 Legalize 有 else）。

## 3. 实施（5 文件，+40 行）

| 文件 | 改动 |
|---|---|
| `src/dev.zig` | 新 `Env.llvm_only`：仅 `llvm_backend=true`，其余 10 个 `*_backend=false`，其他全透传 `full` |
| `src/Compilation/Config.zig` | `use_llvm` 决策块顶部：`hasLlvmSupport → true`（静默恒 LLVM；无 LLVM 的异种 target 走原优雅错误） |
| `src/main.zig` | `-fno-llvm` 改无操作（静默忽略，保持下游逻辑一致） |
| `CMakeLists.txt` | 新缓存 `ZIG_STAGE3_DEV_ENV=llvm_only` → stage3 的 ZIG_BUILD_ARGS 追加 `-Ddev=`（可覆盖回 full） |
| `work/build-fast.sh` | EXTRA 加 `-Ddev=llvm_only`；修正 stale 的 V86 注释（当时 reset 已还原 target.zig，注释名存实亡） |

刻意**没动**：`target.zig zigBackend`（零 switch 噪音）、zig2（full，bootstrap 符号安全：
dev.zig 注释明说 full 会拖 networking 等链接符号进 zig2.c）、其他后端源码（全保留）。

## 4. 验证（16/16）

- 构建：`build-fast.sh` 2m54s 一次过；`0.15.2+ztask.d1561d1ed`
- 体积：stage3 511MB → **346MB（-165MB/-32%）**；zig2 未动（65MB）
- hello：LLVM 编译运行 ✅；`-fno-llvm` 静默同样成功 ✅
- `-ofmt=c`：`panic: development environment llvm_only does not support feature c_backend`
 （信息明确指路；与上游 bootstrap 同款行为，v1 接受，暂不做 clean error）
- zpass 探针 16/16：5 TODO（z_lower NYI）+ 10 干净拒绝 + genrule 上游锚点编译通过

## 5. 纠偏记录（2026-09-04 上午，用户质疑 size）

用户质疑：346MB 不对，master 同样 Debug 不到 100MB；怀疑只是逻辑屏蔽、
引用仍在导致 Sema 分析并发射。**质疑成立一半**：

1. **nm 实证**：二进制确实含自研后端函数（`arch.wasm.CodeGen.*` 等）——
   但来源是 **linker 层直接引用**（`link/Wasm.zig→arch/wasm/CodeGen`、
   `link/C.zig→codegen/c.zig`、`link/SpirV.zig`、Elf/Macho Atom→x86_64 encoder），
   不是 codegen.zig 派发点。master 的 link/Wasm.zig 同样保留这些引用。
2. **曾尝试**给 codegen.zig 5 个 arm 加 comptime-if guard（引用包进未分析分支），
   构建后 size **字节级无变化** → 怀疑 guard 无效。
3. **微探针定案**（`work/tmp/noreturn-probe2.zig`）：noreturn 调用之后放
   `@compileError`，构建**成功** → 证明 **Sema 天然不分析 comptime 已知 noreturn
   之后的代码**。即：`dev.check(...)` 前置本身就已是真正的编译期排除，
   guard 纯冗余 → **已 revert**（`git checkout codegen.zig`），保持 diff 最小。
4. **.text 成分表**（nm，当前二进制）：总 52.7MB；自研后端合计 ~1.2MB
   （spirv 0.8 / c 0.3 / wasm 0.1，x86_64/aarch64/riscv64 **0.0**）；
   LLVM 后端层仅 1.1MB（薄封装，实体在共享 libLLVM）；linkers 5MB。
   346MB 大头是 `.debug_info 66MB + .debug_line 22MB + .debug_str` 等调试段
   ——Debug+共享 LLVM 的正常体量。
5. **master <100MB 之谜（已解，2026-09-04 09:50）**：用户怀疑增量编译陈旧，
   全量干净构建（`./work/build.sh`，8m06s）→ stage3/zig = **78.6MB**（<100MB ✅，
   与 master 记忆一致）。即：346MB 是 zig2 增量缓存的陈旧膨胀（被排除的后端
   代码残留未被 GC），干净构建后瘦身真实生效：511MB → **78.6MB（-85%）**。
   教训：**涉及 dev.Env/后端排除这类全局形态变更后，必须全量构建验 size**；
   增量构建只保正确性（16/16 全绿），不保体积。

## 6. 永久立场（2026-09-04 转正）

- `dev` 是上游原生机制（build.zig `-Ddev` → build_options → dev.zig Env），
  为"reduced feature set"而设计（bootstrap only-c 先例）；`llvm_only` 只是加一档，
  port 友好是结构性的。
- `-Ddev`（功能集）与 `-Doptimize`/`-Dstrip`（优化等级）正交：
  release = ReleaseFast+strip+llvm_only，无需额外工作（cmake 去掉
  ZIG_STAGE3_OPTIMIZE 即 Release+strip，ZIG_STAGE3_DEV_ENV 照跟）。
- 缺省已转正：build.zig `-Ddev` 缺省 `full` → `llvm_only`（显式 `-Ddev=full`
  可恢复全后端对照构建）；`zigBackend` 保持上游原样（合版干净，行为由
  Config 强制等价覆盖）；zig2 维持 core（不发布的 bootstrap 工具）。
- dev/release 全时期：强制 LLVM，其他一律编译时排除。linker 残留 ~1.2MB
  （.text）接受并记录（见 §5.4）。

## 7. 心得

1. **找现成钩子比手写开关强一个数量级**：`dev.Env` 是上游为 bootstrap 精心维护的
   排除机制（noreturn 传播 + else 分支），加一档 20 行达到"零 switch 改动"——
   port 新版 Zig 时只要 Env/Feature 名还在，几乎免维护。
2. **zig2 不瘦是对的**：它是"编译编译器的编译器"，full 的 65MB Release 完全可接受；
   动它会踩 bootstrap 符号坑（networking/linker symbols），收益几乎为零
   （zig2 构建速度不影响日常迭代，stage3 才是）。
3. **静默强制点选 `Config.resolve` 而非各 CLI**：单一决策块覆盖 build-exe/test/run/
   build-system 全路径；CLI 只把 `-fno-llvm` 中和掉保证状态一致。
4. **诚实记录修正**：用户的 zig2 体积预期（几十兆）其实已成立（65MB）；stage3 的
   大头是 Debug 符号而非后端代码——后端的真实收益更多体现在**构建速度**
   （Sema 按需分析：未引用的后端函数体根本不进分析）和**可维护性**
   （z port 只需管 LLVM）。
