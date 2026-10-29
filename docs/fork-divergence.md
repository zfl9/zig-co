# fork 相对上游 0.15.2 的差异账本

本档回答三个问题：**我们改了上游哪些文件、为什么改、下次 pull 会在哪里咬人**。基线是上游 `0.15.2`
（tag 指向 `e4cbd752c8c05f131051f8c873cff7823177d7d3`）。pull 的顺序与逐文件钉子在
`docs/port-checklist.md`；本档只记差异本身。

> 六轮逐文件精读与处置批次已归档：`docs/archive/2026-10-28-upstream-diff-review-rounds.md`（精读与结论）、
> `docs/archive/2026-10-28-upstream-diff-review-dispositions.md`（发现的处置）。

## 0. 基线：recipe ＋ pin

fork 的源码树 `work/zig-src` 没有自己的 `.git`；上游历史留在 `work/zig-src/.git-official` —— 一个
**裸的、depth-1 的 tag 克隆**，被 `.gitignore` 忽略（`/work/zig-src/.git-official/`）。

它不进版本控制不是遗漏，而是它的可再生性：下面这条命令就能从公开 URL 重新导出它（实测 36 MB、约
一分钟），而把一份可重导出的历史塞进仓库只会得到一份没人 review 的 pack。**契约是 recipe ＋ pin**，
两者都编码在 `work/tools/fetch-upstream-baseline.sh` 里（缺基线时自动克隆并核对 pin；`--check` 只核对出来
的 HEAD 是不是 `e4cbd752`）：

```sh
cd work/zig-src
git clone --bare --depth 1 --branch 0.15.2 https://github.com/ziglang/zig.git .git-official
git --git-dir=.git-official config core.bare false   # 否则 --work-tree 被忽略，什么都不会比较
git --git-dir=.git-official read-tree HEAD           # 裸克隆没有索引；缺它则整树报"全删"
```

中间两条缺了会伪装成"整个上游被重写"：索引为空时 `diff 0.15.2` 把每个文件都当删除，本树上是
`0 added / 949986 deleted`。这是本仓库踩过的坑，所以它们在脚本里是硬编码步骤而不是提示。之后差分仍是：

```sh
cd work/zig-src
git --git-dir=.git-official --work-tree="$PWD" diff 0.15.2 --stat
git --git-dir=.git-official --work-tree="$PWD" diff 0.15.2 -U8 -- <file>
```

从仓库根一次拿到合计、且先核对 pin：`./work/tools/fetch-upstream-baseline.sh -- src lib build.zig CMakeLists.txt`。

`--depth 1` 的克隆会警告 `refs/tags/0.15.2 … is not a commit!` —— 浅 tag 克隆的固定噪音；tag 对象本身
已取到（`git cat-file -t 0.15.2` ⇒ `tag`），`diff 0.15.2` 可用。

新文件（`src/z_lowering.zig`、`lib/std/ztask.zig`）是未跟踪状态，不在 `diff` 里，用 `wc -l` 计。

## 1. 总账

| 项 | 数 |
|---|---|
| 修改的上游文件 | **40** |
| 新增文件 | **2**（`src/z_lowering.zig` 10,820 行、`lib/std/ztask.zig` 151 行） |
| 上游侵入 | **+3,765 / −144** |
| 新增总量 | 10,820 + 151 + 3,765 = **14,736 行** |
| `z_lowering.zig` 占比 | **73.4%** |
| 改写强度 | 144 / (3,765 + 144) = **3.7%** |

有删除的文件只有 **18** 个，删除总计 144 行；其余 22 个文件是**纯加法**。

读数时点：2026-10-28，pin `e4cbd752`，命令（`./work/tools/fetch-upstream-baseline.sh` 先核对 pin，
再跑同一条）：

```sh
git --git-dir=.git-official --work-tree="$PWD" diff --numstat 0.15.2 \
    -- src lib/std lib/compiler build.zig CMakeLists.txt
```

数字是测量口径，重测就整段换掉。

## 2. 按角色分组

**A. 词法 / 语法 / ZIR（11 个，+686 / −12）** —— z 方言的定义本身

| 文件 | ± | 内容 |
|---|---|---|
| `lib/std/zig/AstGen.zig` | +358/−5 | 5 条新 ZIR 指令的生成 |
| `lib/std/zig/Zir.zig` | +153/−5 | `Tag u8→u16`、指令载荷 |
| `lib/std/zig/BuiltinFn.zig` | +53/−0 | `@Task()` |
| `lib/std/zig/parser_test.zig` | +43/−0 | `zig fmt` 对 z 关键字的往返回归 |
| `lib/std/zig/AstRlAnnotate.zig` | +37/−1 | 高亮 |
| `lib/std/zig/Parse.zig` | +19/−1 | 关键字 → 节点 |
| `lib/std/zig/Ast.zig` | +8/−0 | 节点枚举 |
| `lib/std/zig/ZonGen.zig` | +6/−0 | keyword 表 |
| `lib/std/zig/tokenizer.zig` | +6/−0 | 6 个 `z_` 关键字 |
| `lib/std/std.zig` | +2/−0 | `pub const ztask` |
| `lib/std/zig/Ast/Render.zig` | +1/−0 | 打印 |

**B. 语义 / IR（12 个，+2,338 / −46）**

| 文件 | ± | 内容 |
|---|---|---|
| `src/Sema.zig` | +1,674/−22 | zfn 的语义分析（最大的一块上游侵入） |
| `src/Air.zig` | +169/−0 | `z_` tag 族、`hasZTag`、`isZResidueTag` |
| `src/Zcu.zig` | +130/−0 | `z_drain_ranges`、`z_frame_ty_of`、`ZDrainRange` |
| `src/InternPool.zig` | +104/−14 | erru 与函数类型的 z 扩展 |
| `src/Air/print.zig` | +76/−2 | `z_` 指令的 AIR 打印 |
| `src/Type.zig` | +56/−6 | tuple 布局与 `fn (` 打印 |
| `src/Air/types_resolved.zig` | +48/−0 | `z_` tag 的类型解析 |
| `src/Zcu/PerThread.zig` | +27/−2 | `wantsLiveness` 迁入 |
| `src/Compilation/Config.zig` | +24/−0 | 强制 LLVM / LLD |
| `src/Air/Legalize.zig` | +15/−0 | `z_` tag 的合法化豁免 |
| `src/Air/Liveness.zig` | +10/−0 | `z_` tag 的 `unreachable` |
| `src/Air/Liveness/Verify.zig` | +5/−0 | 同上 |

**C. 后端（9 个，+403 / −35）**

| 文件 | ± | 内容 |
|---|---|---|
| `src/codegen/llvm.zig` | +358/−30 | `z_` pseudo 的唯一实现 |
| `src/codegen/aarch64/Select.zig` | +12/−0 | backstop |
| `src/codegen.zig` | +8/−1 | `hasZTag` 豁免 liveness |
| `src/arch/riscv64/CodeGen.zig` | +5/−0 | backstop |
| `src/arch/sparc64/CodeGen.zig` | +5/−0 | backstop |
| `src/codegen/c.zig` | +5/−0 | backstop |
| `src/arch/wasm/CodeGen.zig` | +4/−0 | backstop |
| `src/arch/x86_64/CodeGen.zig` | +4/−0 | backstop |
| `src/zig_llvm.cpp` | +2/−4 | assertions |

**D. 驱动 / 构建 / 工具（7 个，+333 / −49）**

| 文件 | ± | 内容 |
|---|---|---|
| `CMakeLists.txt` | +120/−22 | 版本推导、编译单元、stage3 目标 |
| `build.zig` | +78/−9 | 版本推导、`dev` 默认、LLVM 默认 |
| `src/dev.zig` | +63/−0 | `.llvm_only` 枚举值与分类断言 |
| `src/print_zir.zig` | +37/−0 | ZIR 打印 |
| `src/main.zig` | +16/−4 | `-fno-llvm` / `-fno-lld` 忽略 |
| `lib/compiler/build_runner.zig` | +10/−6 | `zig build` 默认全量摘要（§4） |
| `src/Compilation.zig` | +9/−8 | C/C++ 优化级别映射（§4） |

**E. 链接（1 个，+5 / −2）**

| 文件 | ± | 内容 |
|---|---|---|
| `src/link/MachO/Atom.zig` | +5/−2 | MachO x86_64 重定位放宽 |

## 3. 五处需要人脑逐行审的改写点

删除的 144 行里，绝大多数是机械的（enum 成员表、注册表项、`+#` 计数、版本串拼接）。
剩下五处是**改写上游行为**：

1. `CMakeLists.txt` + `build.zig`（30 行）：上游的 `git describe` 版本推导被替换成指纹注入
2. `src/Sema.zig`（22 行）：`wantSafetyByMode` 提取、`.zir_call` 的 `num_args`、`analyzeCall` 的
   `inferred_error_set` 分支、`func_index` 参数化
3. `src/codegen/llvm.zig`（28 行）：`iterateParamTypes` 重构
4. `src/InternPool.zig`（14 行）：erru payload 传播、`TypeTuple` 布局
5. `src/Type.zig`（6 行）：tuple 与 `fn (` 的打印

## 4. 两处 fork 个性化默认值

两处都不属于 z 语义，但同样是上游侵入：上游若自己改了对应行为，合并时按 `docs/port-checklist.md`
处置，不要静默保留两份。

### `lib/compiler/build_runner.zig`：`zig build` 的默认摘要

| 项 | 值 |
|---|---|
| 文件 | `lib/compiler/build_runner.zig`（+10/−6） |
| 内容 | `Run.summary` 的非 watch 默认 `.failures` → `.all`；`printUsage` 五行把 `all` 标为默认、`new` 标为 `--watch` 默认、`failures` 去掉 `(Default)`；成功路径注释改成事实 |
| 为什么放在这一层 | runner 已拥有完整解析，默认值放在解析终点最小；`build.zig`、`std.Build`、参数注入与自定义 runner 四条路都被逐个排除（见 `docs/discussions/2026-10-26-zig-build-summary-default.md` §5） |
| 钉子 | 新门 `work/tools/check-build-summary-default.sh`（`run-reject.sh` 第 24 道，读三种调用的行为而非源码；变异验证读安装副本那一行即 FAIL） |
| 上游同步要点 | 上游若日后自己改默认值或帮助文本，`check-build-summary-default.sh` 会先红；合并时按 `docs/port-checklist.md` 处置，不要静默保留两份默认 |

### `src/Compilation.zig` ＋ `src/main.zig`：C/C++ 优化级别映射

| 项 | 值 |
|---|---|
| 文件 | `src/Compilation.zig`（+9/−8）、`src/main.zig`（本处 +9/−0）；两者都在 §2 的 D 组 |
| 内容 | `addCCArgs` 的 `.ReleaseFast` 从 `-O2` 改为 `-O3`（`.ReleaseSafe` 的交叉引用注释改写为自足表述）；`ClangArgIterator` 的 `.optimize` 分支把所有级别都转发进 `cc_argv`，`-O4` 归一化为 `-O3` |
| 为什么值得改 | 粗粒度 `OptimizeMode` 只有四级，`zig cc -O1/-O2/-O3` 全被折成同一级，连 C 对象缓存键都相同；改后级别既到达 Clang 也进入缓存键 |
| 已知副作用 | `addCCArgs` 的另一个调用方 `src/libs/wasi_libc.zig` 在 wasi 目标下也会拿到 `-O3`；本仓语料不含 wasi 目标 |
| 钉子 | 新门 `work/tools/check-c-opt-flags.sh`（`run-reject.sh` 第 25 道）：参数表 ＋ 模块模式映射 ＋ 两条路端到端跑起来 |
| 上游同步要点 | 上游的 `-O2` 是**有意选择**（注释给了 UB 论证）。合并上游时若它仍写 `-O2`，这是我们的差异而不是上游回归；`check-c-opt-flags.sh` 会先红，按 `docs/port-checklist.md` 处置 |

## 5. 记录在哪

- 六轮精读的逐文件证据、结论与订正：`docs/archive/2026-10-28-upstream-diff-review-rounds.md`
- 六轮发现的处置批次：`docs/archive/2026-10-28-upstream-diff-review-dispositions.md`
- pull 的流程与逐文件钉子：`docs/port-checklist.md`
