# 相对上游 0.15.2 的完整 diff review

目的是回答三个问题：**z 方言的设计是否 ok**、**是否 port-friendly**、**是否逻辑自洽**。

基线是上游 `0.15.2`（tag 指向 `e4cbd752c8c05f131051f8c873cff7823177d7d3`）。fork 的源码树
`work/zig-src` 没有自己的 `.git`；上游历史留在 `work/zig-src/.git-official` —— 一个**裸的、depth-1
的 tag 克隆**，被 `.gitignore` 忽略（`/work/zig-src/.git-official/`）。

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

新文件（`src/z_lower.zig`、`lib/std/ztask.zig`）是未跟踪状态，不在 `diff` 里，用 `wc -l` 计。

## 1. 总账

| 项 | 数 |
|---|---|
| 修改的上游文件 | **39** |
| 新增文件 | **2**（`src/z_lower.zig` 10,636 行、`lib/std/ztask.zig` 135 行） |
| 上游侵入 | **+3,759 / −142** |
| 新增总量 | 10,636 + 135 + 3,759 = **14,530 行** |
| `z_lower` 占比 | **73.2%** |
| 改写强度 | 142 / (3,759 + 142) = **3.6%** |

有删除的文件只有 17 个，删除总计 142 行；其余 22 个文件是**纯加法**。

读数时点：2026-10-26，pin `e4cbd752`，命令 `git --git-dir=.git-official --work-tree="$PWD" diff
--numstat 0.15.2`（即 `./work/tools/fetch-upstream-baseline.sh -- src lib build.zig CMakeLists.txt`）。
上一版记录的 36 文件 / +3,598 / −124 是在 `96abf22c` 时点量的；用同一条命令重建那个时点的树，复现得到
**36 / +3,598 / −124**，逐文件差异如下（"增量"两列是 added/deleted 各自的变化量，负数表示变少）：

| 文件 | 上次 | 现在 | 增量 | 来源 |
|---|---|---|---|---|
| `CMakeLists.txt` | +107/−21 | +120/−22 | +13/+1 | 构建接线 |
| `build.zig` | +67/−9 | +78/−9 | +11/+0 | 构建接线 |
| `lib/compiler/build_runner.zig` | — | +10/−6 | 新增文件 | `zig build` 默认全量摘要 |
| `lib/std/zig/AstGen.zig` | +348/−5 | +358/−5 | +10/+0 | z 语法落地 |
| `lib/std/zig/AstRlAnnotate.zig` | +28/−1 | +37/−1 | +9/+0 | z 高亮 |
| `lib/std/zig/Zir.zig` | +152/−5 | +153/−5 | +1/+0 | z 指令落地 |
| `lib/std/zig/parser_test.zig` | — | +43/−0 | 新增文件 | `zig fmt` 对 z 关键字往返回归 |
| `src/Air.zig` | +166/−0 | +169/−0 | +3/+0 | z 相关 Air 标签 |
| `src/Air/Legalize.zig` | +15/−0 | +14/−0 | −1/+0 | 注释/归属整理 |
| `src/Air/print.zig` | +78/−2 | +76/−2 | −2/+0 | 注释/归属整理 |
| `src/Air/types_resolved.zig` | +52/−0 | +48/−0 | −4/+0 | 注释/归属整理 |
| `src/Compilation.zig` | — | +9/−8 | 新增文件 | C/C++ 优化级别映射 |
| `src/Compilation/Config.zig` | +15/−0 | +24/−0 | +9/+0 | zpass 配置 |
| `src/Sema.zig` | +1683/−22 | +1674/−22 | −9/+0 | z 语义落地后的收敛 |
| `src/Type.zig` | +53/−6 | +56/−6 | +3/+0 | 同上 |
| `src/Zcu.zig` | +128/−0 | +130/−0 | +2/+0 | 同上 |
| `src/codegen/aarch64/Select.zig` | +13/−0 | +12/−0 | −1/+0 | 注释/归属整理 |
| `src/codegen/llvm.zig` | +313/−29 | +358/−30 | +45/+1 | 元组零 bit debug-info 偏移等上游修复 |
| `src/main.zig` | +6/−2 | +16/−4 | +10/+2 | `zig cc -O` 原样转发 |

其余 20 个文件两时点完全相同。39 = 36 + 本轮新增的三个文件（`build_runner.zig`、`parser_test.zig`、
`Compilation.zig`），行数增量 +161/−18 与上表逐行相加一致。

## 2. 按角色分组

**A. 词法 / 语法 / ZIR（10 个，+581 / −12）** —— z 方言的定义本身

| 文件 | ± | 内容 |
|---|---|---|
| `lib/std/zig/tokenizer.zig` | +7/−0 | 6 个 `z_` 关键字 |
| `lib/std/zig/Parse.zig` | +20/−1 | 关键字 → 节点 |
| `lib/std/zig/Ast.zig` | +9/−0 | 节点枚举 |
| `lib/std/zig/Ast/Render.zig` | +2/−0 | 打印 |
| `lib/std/zig/ZonGen.zig` | +7/−0 | keyword 表 |
| `lib/std/zig/AstRlAnnotate.zig` | +29/−1 | 高亮 |
| `lib/std/zig/AstGen.zig` | +349/−5 | 5 条新 ZIR 指令的生成 |
| `lib/std/zig/Zir.zig` | +153/−5 | `Tag u8→u16`、指令载荷 |
| `lib/std/zig/BuiltinFn.zig` | +54/−0 | `@Task()` |
| `lib/std/std.zig` | +3/−0 | `pub const ztask` |

**B. 语义 / IR（12 个，+2,371 / −44）**

| 文件 | ± | 角色 |
|---|---|---|
| `src/Sema.zig` | +1,684/−22 | z_fn 的语义分析（最大的一块上游侵入） |
| `src/Air.zig` | +167/−0 | `z_` tag 族、`hasZTag`、`isZResidueTag` |
| `src/Zcu.zig` | +129/−0 | `z_drain_ranges`、`z_frame_ty_of`、`ZDrainRange` |
| `src/InternPool.zig` | +105/−14 | erru 与函数类型的 z 扩展 |
| `src/Air/print.zig` | +79/−2 | `z_` 指令的 AIR 打印 |
| `src/Type.zig` | +54/−6 | tuple 布局与 `fn (` 打印 |
| `src/Air/types_resolved.zig` | +53/−0 | `z_` tag 的类型解析 |
| `src/Zcu/PerThread.zig` | +28/−2 | `wantsLiveness` 迁入 |
| `src/Compilation/Config.zig` | +16/−0 | 强制 LLVM / LLD |
| `src/Air/Legalize.zig` | +16/−0 | `z_` tag 的合法化豁免 |
| `src/Air/Liveness.zig` | +11/−0 | `z_` tag 的 `unreachable` |
| `src/Air/Liveness/Verify.zig` | +6/−0 | 同上 |

**C. 后端（9 个，+368 / −33）**

| 文件 | ± | 角色 |
|---|---|---|
| `src/codegen/llvm.zig` | +314/−28 | `z_` pseudo 的唯一实现 |
| `src/codegen/aarch64/Select.zig` | +14/−0 | backstop |
| `src/codegen.zig` | +9/−1 | `hasZTag` 豁免 liveness |
| `src/codegen/c.zig` | +6/−0 | backstop |
| `src/arch/{x86_64,riscv64,sparc64,wasm}/CodeGen.zig` | 各 +4~6/−0 | backstop |
| `src/zig_llvm.cpp` | +3/−4 | assertions |

**D. 驱动 / 构建 / 工具（5 个，+285 / −32）**

| 文件 | ± | 角色 |
|---|---|---|
| `CMakeLists.txt` | +108/−21 | 版本推导、编译单元、stage3 目标 |
| `build.zig` | +68/−9 | 版本推导、`dev` 默认、LLVM 默认 |
| `src/dev.zig` | +64/−0 | `.llvm_only` 枚举值与分类断言 |
| `src/print_zir.zig` | +38/−0 | ZIR 打印 |
| `src/main.zig` | +7/−2 | `-fno-llvm` / `-fno-lld` 忽略 |

## 3. 五处需要人脑逐行审的改写点

124 行删除里约 80 行是机械的（enum 成员表、注册表项、`+#` 计数、版本串拼接）。剩下五处是
**改写上游行为**，本档按轮次逐个审：

1. `CMakeLists.txt` + `build.zig`（30 行）：上游的 `git describe` 版本推导被替换成指纹注入
2. `src/Sema.zig`（22 行）：`wantSafetyByMode` 提取、`.zir_call` 的 `num_args`、`analyzeCall` 的
   `inferred_error_set` 分支、`func_index` 参数化
3. `src/codegen/llvm.zig`（28 行）：`iterateParamTypes` 重构
4. `src/InternPool.zig`（14 行）：erru payload 传播、`TypeTuple` 布局
5. `src/Type.zig`（6 行）：tuple 与 `fn (` 的打印

## 4. 第 1 轮：版本与构建

范围：`CMakeLists.txt`、`build.zig`、`src/dev.zig`、`src/Compilation/Config.zig`、`src/main.zig`。

### 4.1 版本策略

`0.15.2+ztask`，dev 构建是 `0.15.2+ztask.<hash>`，stage3 是 `0.15.2+ztask.<source-fingerprint>`。

三个决策都站得住：

- **patch 跟上游**（`0.15.2`），fork 只靠 `+ztask` 标记 ⇒ 用户程序里 `version.patch == 2` 之类的检查
  仍然成立。
- **`+` 后是 build metadata**，semver 规定它不参与优先级比较 ⇒ `0.15.2+ztask` 与上游 `0.15.2`
  **排序相等**。上游的 dev 形态是 `-dev.N+hash`，`-dev.N` 是 pre-release，**排在 0.15.2 之下**，
  版本检查可能误拒——所以换掉它是对的，不是风格偏好。
- **cache 隔离**：zig 的 cache manifest 键里有版本串，`+ztask` 让它与上游产物不互撞。

`CMakeLists.txt` 里两处 `VERSION_EQUAL` 比较前用 `string(REGEX REPLACE "\\+.*$" "" ...)` 剥掉后缀，
因为 CMake 的 `VERSION_EQUAL` 不认 `+`。这是必要的，不是绕路。

`RESOLVED_ZIG_VERSION`（bootstrap 版本）与 stage3 版本**刻意分开**：前者的值在 configure 时烘进
`stage1/config.zig.in`，后者由 `work/build.sh` 每次传新指纹。注释记录了实测理由——一个 465 个提交
之前的 configure 值会一直把旧 hash 链进去。这个分离是对的。

### 4.2 `CMakeLists.txt`

除版本策略外还有三处改动：

- **`-Denable-llvm` 从 `ZIG_BUILD_ARGS` 移除**，改由 `build.zig` 的
  `enable_llvm orelse !only_c` 默认打开。配合 `-Ddev=llvm_only` 默认值，stage3 恒为
  "LLVM 后端 + full 命令集"。zig2 仍走 `full`（`-Ddev` 只进 stage3 的参数表），bootstrap 安全。
- **`stage3` 从 `add_custom_command(OUTPUT ...)` 改成无条件 `add_custom_target(COMMAND ...)`**。
  理由写在注释里：stage3 的输入是 `lib/` 与 `src/` 下所有 Zig 源，只有 zig2 自己会 hash 它们，
  CMake 拿不到文件级依赖图，于是改源后 custom command 判定"输出比依赖新"而 **no-op**——上游
  包装脚本只好删掉二进制强制重建。无条件执行让 zig2 的内容缓存决定重编什么（暖树约 0.3 秒）。
  这是**修上游的真实缺陷**，不是权宜。
- **`stage3.args` 用 `file(WRITE)` 落盘**，供 `work/build.sh` 直接调 zig2 时逐字读回。注释明说两条
  路径不可互换：`cmake --build` 会拖上 zig2 重建（CMake 从 COMMAND 里的 `zig2` 推出目标级依赖，
  而 zig2 依赖全部编译器源），直调则跳过。

### 4.3 `build.zig`

- `enable_llvm orelse !only_c`、`dev_env orelse (only_c ? .bootstrap : .llvm_only)`：两个默认值
  一起表达"LLVM 是唯一后端、命令集不缩"。
- **交叉守卫**：`dev_env == .llvm_only and !enable_llvm` 直接 `exit(1)`。理由是错配会编出一个
  translate-c / `zig cc` **运行期才失败**、compiler_rt 选择可能走到 `unreachable` 的编译器。
  这条守卫是对的：比让它编出来再炸强。
- `version-metadata` 选项：给了就跳过 git 查询，`0.15.2+ztask.<metadata>` 直接拼出。
- `git describe` 失败时退回 `git rev-parse --short=9`——因为 fork 的仓库没有 tag，这条 fallback 是
  **常用路径**而不是异常路径。`git describe` 输出不可解析时也有同样的 fallback。
- dev 分支里 `_ = commit_height;`：解析了但不用（fork 不编码提交数）。保留解析是为了让分支判定
  （`mem.count(u8, git_describe, "-") == 2`）与上游同形。

### 4.4 `src/dev.zig`（本档目前见到的最强的一处门）

`.llvm_only` 是一个 fork-only 枚举值，`supports()` 里按 `_backend` / `_linker` 两组显式分类，
`else => Env.full.supports(feature)` 让命令集整体跟随 `full`。

真正的设计在文件尾部的 `comptime` 断言：它遍历 `std.meta.fields(Feature)`，要求每个 `*_backend`
在 `.llvm_only` 下恰好只有 `.llvm_backend` 为真、每个 `*_linker` 恰好只有 `.lld_linker` /
`.macho_linker` 为真，否则 `@compileError`。

这条断言堵的是一个**测试看不见**的失效方向：上游将来新增一个后端，`else => full.supports`
会把它**打开**，而这个构建的目的恰恰是"只有 LLVM"；新后端能用，所以没有任何测试会变红。
用编译错误替代测试，是这里唯一正确的选择。边界也清楚：只管 `_backend` / `_linker` 两种命名后缀，
其他 feature 需要人判断。

`.macho_linker` 被保留有具体理由（ad-hoc 签名与增量模式），注释写了。

### 4.5 `src/Compilation/Config.zig`

两个早退：

- `use_llvm`：`if (target_util.hasLlvmSupport(target, target.ofmt)) break :b true;` 插在最前，
  短路上游整段启发式（`-fno-llvm`、`use_lib_llvm`、优化模式偏好、自建后端稳健性比较）。
- `use_lld`：`if (use_llvm) break :b true;` 插在"ofmt 是否支持 LLD"判定之后，所以格式不支持
  LLD 的仍走 `LldIncompatibleObjectFormat` 的优雅报错。

两者与 `main.zig` 的"静默忽略 `-fno-llvm` / `-fno-lld`"一致：CLI 不收 flag，Config 强制，`dev.check`
在编译期把 native 路径变成 `unreachable`。三层方向相同。

一个未写的后果：`-fno-libllvm` 配 `-femit-bin` 在 fork 里会报 `EmittingBinaryRequiresLlvmLibrary`
（后置检查 `if (!use_lib_llvm and use_llvm)` 仍可达），而上游会安静地退回自建后端。fork 报错是
**对的**（自建后端已编译掉，安静退回只会出坏二进制），但注释里没提这条路径。

### 4.6 `src/main.zig`

`-fno-llvm`、`-fno-lld` 两个分支改为空语句加注释，不做任何记录。方向与 Config 一致。

## 5. 第 1 轮发现

| 编号 | 严重度 | 判词 |
|---|---|---|
| R1-01 | 中 | `-Dversion-metadata` 空串的防线在三个地方**不对称**，D102 的精确根因在这里（见下） |
| R1-02 | 低 | `CMAKE_CONFIGURE_DEPENDS` 在 fork 树里指向不存在的 `.git/HEAD`，该依赖永不生效 |
| R1-03 | 低 | `use_llvm` 早退让上游 `error.EmittingLlvmModuleRequiresLlvmBackend` 不可达（方向一致，无害） |
| R1-04 | 低 | `-fno-libllvm -femit-bin` 的行为差异成立但未写进注释 |
| R1-05 | 观察·好 | `dev.zig` 的 comptime 分类断言：用编译错误堵住"上游新增后端被静默启用"这个测试看不见的方向 |
| R1-06 | 观察·好 | `stage3` 改无条件 `add_custom_target` 是修上游真实缺陷（stage3 无文件级依赖 → 改源后 no-op） |
| R1-07 | 观察·好 | `llvm_only` + `!enable_llvm` 的交叉守卫在 `build.zig` fail loud，避免运行期才失败的编译器 |

**R1-01 的根因链**（D102 已裁定"今天不可达、只记账"，此处记录精确位置以便将来一行修掉）：

1. `work/build.sh:302` 经 CMake：`-DZIG_STAGE3_VERSION_METADATA="$SOURCE_FP"`，空值会被
   `CMakeLists.txt` 的 `if(NOT "${ZIG_STAGE3_VERSION_METADATA}" STREQUAL "")` 挡掉——**有守卫**。
2. `work/build.sh:323` 直调 zig2：`STAGE3_ARGS+=("-Dversion-metadata=$SOURCE_FP")`，**无守卫**，
   空指纹会变成字面量 `-Dversion-metadata=`。
3. `build.zig` 的 `if (opt_version_metadata) |metadata| break :v b.fmt("{s}.{s}", ...)`，**接受空串**，
   于是版本是 `0.15.2+ztask.`——`+` 后跟空 identifier，非法 build metadata。

一行修法：`if (opt_version_metadata) |metadata| if (metadata.len != 0) break :v ...`。今日不可达是因为
`source-stamp.sh` 恒返回非空指纹；缺口是**三家防线里两守一漏**，不是"没有防线"。

**R1-02 的具体形态**：`set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
"${PROJECT_SOURCE_DIR}/.git/HEAD")` 用的是字面路径，而 `work/zig-src` 里没有 `.git`——同一份文件顶部的
注释明确说"git -C 会向上找到父仓库的 .git"，两处口径不一致。影响限于 bootstrap 版本号可能陈旧
（stage3 用指纹，不受影响），实际后果为零。

## 6. 第 1 轮结论

**port-friendly：好。** 这一组的五个文件里，真正的 z 方言逻辑只有 `dev.zig` 的 `.llvm_only` 分类
（64 行，自包含）和两个 Config 早退（4 行）。其余全是"版本串怎么来"与"构建怎么触发"，与 z 方言
无关，跟着上游走一遍即可。上游侵入最深的地方反而是**最可替换的地方**。

**逻辑自洽：三处一致性问题，都不影响正确性。** `-fno-llvm` / `-fno-lld` 的 CLI→Config→`dev.check`
三层方向一致；`llvm_only` / `enable_llvm` 的交叉约束在 build 期 fail loud；"只剩 LLVM"在
`dev.zig`（分类）→ `Config.zig`（强制）→ 四个 arch 后端（`unreachable`）→ `Liveness`（`unreachable`）
四层都堵。唯一不成一条线的是 R1-01 的空串守卫。

**设计 ok：是。** 版本策略的 semver 论证、bootstrap/stage3 版本分离、`stage3` 目标改无条件执行，
三条都给出了实测理由（不是偏好），且理由都能在代码注释里追溯到。

## 7. 第 2 轮：词法 / 语法 / ZIR

范围：A 组 10 个文件（`tokenizer` / `Parse` / `Ast` / `Ast/Render` / `ZonGen` / `AstRlAnnotate` /
`AstGen` / `Zir` / `BuiltinFn` / `std.zig`）。

### 7.1 方言的形状：2 个关键字 + 1 个 AST 节点 + 6 个 builtin

源码层只新增 **2 个关键字**：`z_fn`、`z_call`。其余 z 概念都是 builtin：`@yield` / `@task` /
`@Task` / `@spawn` / `@resume` / `@cancel`（`BuiltinFn.zig` 加 6 个 `Tag` 成员；`Air` 里那些
`z_spawn`、`z_label` 之类**不是源码关键字**，是伪指令）。

这个切分是对的：需要**语法位置**的只有两处——`z_fn` 声明一个协程函数，`z_call` 是前缀式调用
（`z_call f()` 的结果可以继续参与运算，`z_call f() + 1` 由 `parseCurlySuffixExpr` 决定解析为
`(z_call f()) + 1`）。其余四个都是普通函数调用形式，builtin 就够。

`z_fn` **不新增 AST 节点**：`Parse.parseFnProto` 让 `keyword_z_fn` 与 `keyword_fn` 共用
`fn_proto`，`main_token` 保留原始关键字，下游一律用 `tree.tokenTag(fn_proto.ast.fn_token)`
判断。这是本轮最重要的一处 port-friendly 决定——上游对 `fn_proto` 的所有遍历、`firstToken` /
`lastToken`、`renderToken`、`fullFnProto` 都无需改动。

`z_call` 则**必须**有新节点（`.@"z_call"`，data 是 `.node` 指向内层 call），因为它占一个表达式
位置，上游的 `firstToken` / `lastToken` / `Render` 都要认识它。

机械验证：`lib/std/zig` 里 `keyword_fn` 的硬编码共 4 处（`Parse` 的容器成员表 ×2、
`parsePrimaryTypeExpr`、`tokenizer` 的关键字表），**全部**成对加了 `keyword_z_fn`；
`parseFnProto` 内部改成 `p.eatToken(.keyword_fn) orelse p.eatToken(.keyword_z_fn)`。

### 7.2 ZIR 层

`Zir.Inst.Tag` 从 `enum(u8)` 变成 `enum(u16)`。实测成员数：**252 个上游成员 + 10 个 z 成员
= 262**，超过 u8 的 256——扩宽是必需，不是保守。（`Zir.zig` 里那句 port note 写的是
“251/256”，与实际差 1，不影响结论：u8 只剩 4 个空槽，装不下 10 个。）

port note 本身写对了方向（“if upstream later widens or reclaims tags itself, this can be
reverted”），但落点有问题，见 R2-01。

三个复用决定都省掉了整块载荷：

- `z_call` 复用 `Inst.Call` 载荷（`.pl_node`），`field_call` 语法下的 `z_call obj.m()` 复用
  `Inst.FieldCall` 并置 `flags.is_z_call`——因为 `Call` 载荷没有 receiver 的位置。代价是
  `PackedArgsLen` 从 `u27` 降到 `u26`（单次调用实参上限 6700 万，无实际影响），而 `Flags`
  的 `@sizeOf == 4` 断言仍然成立。
- `is_z_fn: bool` 塞进 `Inst.FuncFancy.Flags`（`_ : u23` → `u22`）。
- 两个“结果位置类型”伪指令 `z_resume_arg_ty` / `z_ctx_init_args_ty`：AstGen 把它们当
  `@as` 那样的 RL 使用，于是 `@resume(task, .{...})` 的 struct literal **直接成形为**
  `ResumeArg`、`@spawn` 的第四参数直接成形为 `init` 的参数 tuple，Sema 不需要重建。

新增的 `comptime` 断言（`Data` union fields 与 `Data.FieldEnum` 逐位同名、同索引、连续）是本轮
见到的最有价值的一处门，理由写在注释里：`data_tags` 是 `directEnumArray`，而 ZIR 缓存装载器会
把 `Data.FieldEnum` 的值写进 union 的隐式安全 tag；只在两张表之一加成员会让其后每个映射错位，
并造出 union 装不下的值。

`isNoReturn` / `isAlwaysVoid` / `findTrackableInner` 三张 tag 表都加了 z 成员，且每组都写了
“为什么归入这个组”的一句话（从不出错／总是 void／纯引用无体）。`findTrackableInner` 用
`inline .call, .field_call, .@"z_call"` 复用 `Inst.Call` 的 defer 追踪。

### 7.3 AstGen 的契约

- `pub const z_hidden_param_count = 3`：**整个编译器唯一的定义**（注释明说 Sema / z_lower /
  llvm.zig 都从这里读），类型是 `comptime_int` 以免每处加 cast。
- `z_fn_stack` + `z_defer_depth`：函数嵌套栈（容器层为空）+ 当前 body 的 defer 深度。
  两者都在 `fnDeclInner` 入口保存、`defer` 恢复，所以内层函数不继承外层的 defer 区域，
  兄弟函数互不可见——`has_yield` / `has_call` 只统计当前 body。
- 分类检查（`compositor` / `leaf`）：`fnDeclInner` 尾部读当前层（用**索引**而不是指针，注释写明了
  “nested pushes may reallocate, so storing a pointer is unsafe”），`has_yield and has_call` 拒、
  两者都无也拒。这是在 AstGen 就把“一个 z_fn 属于哪一类”钉死，Sema 不必重算。
- 拒绝清单（全部 `failTok` / `failNode` 带源位置）：`z_fn` 不能 inline、不能 export、不能用显式
  callconv、不能 variadic、声明必须有 body、`@yield` 与 `z_call` 不能混、不能为空、`@yield` /
  `z_call` 不能在 defer/errdefer 里（`z_defer_depth > 0`）、`@yield` / `z_call` / `@task` 不能在
  非 z_fn 里。
- 隐藏参数的发射：给 `*anyopaque` / `?*anyopaque` 手工拼 `ptr_type` 指令 + `addBreakWithSrcNode`
  + `addParam`，末尾 `assert(hidden_expected == hidden_param_inst)` 钉住索引。
- `zEmitSiteDrain`：把 `genDefers(.normal_only)` 生成到一个 `makeSubBlock` 出来的侧子体，再
  splice 进 `astgen.extra`，最后通过调用者的 `gz` 发射 `z_defer_drain`。它的注释是本档见到的
  最完整的一份契约说明——解释了 `makeSubBlock` **共享调用者缓冲区**、`unstack` 只回卷自己的
  长度、因此 splice 必须早于 `unstack` 与任何调用者 append；并列出三层对应物（Sema 的
  `zirZDeferDrain` 空 range 跳过、flat emitter 未 splice 则 `ice`），三层的契约
  “no live plain defer → no instruction → no entry → nothing to splice”一致。末尾还有一条
  assert 钉住 `countBodyLenAfterFixupsExtraRefs` 与 `appendBodyWithFixupsExtraRefsArrayList`
  的漂移。

`callExpr` 加了一个 `direct_tag` 参数（上游签名 +1，两个调用点改），`z_call` 就是靠它把
`.call` 换成 `.@"z_call"`，并置 `is_z_call`。这是本轮唯一的“改上游函数签名”，改动面最小。

### 7.4 三个“旁观者”文件的处理

- `Ast/Render.zig`：`fn_proto` 分支无需改动（`renderToken` 从 `main_token` 的 lexeme 还原，
  而 `keyword_z_fn` 的 lexeme 是 `"z_fn"`）；只加了 `.@"z_call"` 到前缀表达式组。
- `ZonGen.zig`：`z_call` 报**编译错误**而不是 `unreachable`，注释给了理由——`parseZon` 不强制
  ZON 子集（上游自己的 TODO 承认），手写的 `.zon` 可以带一个，所以该打印的是编译错误。
  `z_fn` 不需要 arm，因为 `fn_proto` 家族已经把函数类型全拒了。
- `AstRlAnnotate.zig`：`z_call` 照 `.call` 家族的方式注解（fn_expr 用 `none`、params 用
  `type_only`、返回 false），并写了 NOTE 把它绑在上游那句
  “TODO: once function calls are passed result locations this will change” 上——上游改，这处
  跟着改。这种“把 fork 的复制与上游 TODO 显式绑定”的写法值得保留。

### 7.5 实测

- `zig fmt` 对 z 方言**渲染正确**：对 210 个不符合格式的测试文件逐一看 diff，差异全部是
  单行 `ZTaskContext` struct 展开、行尾注释对齐、`.{ 2` → `.{2` 这类纯格式问题，**没有一处**
  与 `z_fn` / `z_call` 的渲染有关。
- `parser_test.zig` 里 `z_fn` / `z_call` 的覆盖是 **0 处**（见 R2-03）。

## 8. 第 2 轮发现

| 编号 | 严重度 | 判词 |
|---|---|---|
| R2-01 | 中 | `Zir.zig` 的 port note 引用裸文档名 `z-semantics-spec`，指向的是**冻结的历史档**，且这类裸名绕过了 `check-source-doc-refs.py` |
| R2-02 | 中 | `AstRlAnnotate` 说 `@resume` / `@cancel` / `@spawn` 的参数“无结果位置语义”，而 AstGen 真的给了 `.rl = .ty`；今天结果相同，两处描述相反 |
| R2-03 | 中低 | `parser_test.zig` 对 2 个新关键字与 1 个新 AST 节点的 `zig fmt` 往返覆盖为 **0** |
| R2-04 | 中低 | **210 / 554** 个含 `z_fn` 的测试文件不符合 `zig fmt`（38%），全部是纯格式差异 |
| R2-05 | 低 | `AstRlAnnotate` 的 `.@"z_call"` 分支逐字复制 `.call` 分支 10 行，可用一次转调替代并自动继承上游变化 |
| R2-06 | 低 | `zNoteYield` / `zNoteCall` / `zCheckInZFn` 三者结构同形，只差错误文案 |
| R2-07 | 观察·好 | `Zir.zig` 的 `Data` union ↔ `Data.FieldEnum` 逐位断言：堵住 `data_tags` 错位写进 union tag byte |
| R2-08 | 观察·好 | `z_call` 复用 `Call` / `FieldCall` 载荷 + 一个 `is_z_call` bit，不新增载荷族 |
| R2-09 | 观察·好 | `z_fn` 复用 `fn_proto` 节点，不新增 AST 节点；`keyword_fn` 的 4 处硬编码全部成对扩写 |
| R2-10 | 观察·好 | `zEmitSiteDrain` 把三层契约写在一处，并用 assert 钉住 `countBodyLen` / `appendBody` 的漂移 |
| R2-11 | 观察·好 | `z_hidden_param_count = 3` 单一定义，Sema / z_lower / llvm 同源 |
| R2-12 | 观察·好 | `ZonGen` 对 `z_call` 报编译错误而非 `unreachable`，理由（parser 不强制 ZON 子集）写在旁边 |
| R2-13 | 观察·好 | `fnDeclInner` 的 z_fn 拒绝清单完备且早（inline / export / callconv / variadic / 无体 / 混用 / 空 / defer 内挂起） |
| R2-14 | 观察 | 隐藏参数手抄上游 `ptrType` 的发射尾部 30 行（`ptrType` 需要 `Ast.full.PtrType`，无法直接复用），有 `assert` 兜底；可抽取 `emitSinglePtrType` |

### R2-01：port note 指向冻结档

`Zir.zig` 的扩宽注释写着：

```
// Port note: if upstream later widens or reclaims tags itself, this can be reverted (see
// z-semantics-spec).
```

`z-semantics-spec` 是**裸文档名**，指向 `docs/sessions/2026-09-04-z-semantics-spec.md`——一份
`docs/sessions/**` 下的**冻结历史快照**。两个问题：

1. 冻结档不会再改，把一个“将来可回退”的判据挂在它上面，读到的人无法从那里得到当前结论。
2. `check-source-doc-refs.py` 检的是 `docs/....md` 这类**路径形式**，裸名（`z-semantics-spec`）
   不在它的模式里，所以这条引用从未被任何门看见。

正确落点应当是**代码自己**：注释已经说清了“upstream 若扩宽或回收 tag 就可以撤回”，把
`(see z-semantics-spec)` 删掉，判据就完整了。若确实需要指路，应该指向活的规格档（
`docs/zpass-final.md` 或术语表），而且用脚本能看见的形式。

### R2-02：`@resume` / `@cancel` / `@spawn` 参数的结果位置，两处说法相反

AstGen 对这三个 builtin 的参数是这样处理的（`builtinCall`）：

- `@resume` / `@cancel`：`task` 用 `.rl = .none`，`arg` 用 `.rl = .{ .ty = <z_resume_arg_ty> }`
- `@spawn`：前三个参数 `.rl = .none`，第四参数 `.rl = .{ .ty = <z_ctx_init_args_ty> }`

而 `AstRlAnnotate.builtinCall` 把它们并进一个 arm：

```zig
// z-pass primitive instructions: every argument is an ordinary expression
// (no result-location semantics).
.cancel, .@"resume", .spawn, .task, .yield => {
    for (args) |arg_node| { _ = try astrl.expr(arg_node, block, ResultInfo.none); }
    return false;
},
```

`ResultInfo` 有两个维度：`have_type` / `have_ptr`。`.rl = .ty` 对应的是 `type_only`
（有类型、无指针），不是 `none`（无类型、无指针）。也就是说注释里的
“no result-location semantics” 与事实不符，用 `none` 也不等于 AstGen 的 `type_only`。

**今天为什么没炸**：`nodes_need_rl` 只记录“需要真实结果指针”的节点，而 `type_only` 与 `none`
都不产生 ptr 标记，所以集合相同；AstGen 对这三个 builtin 的参数又是**直接**给 RL（不查
`nodes_need_rl`），两条路今天碰不到一起。

**为什么仍然要记**：这是两处描述同一件事的地方给出相反说法。一旦 AstGen 改成查
`nodes_need_rl`（或者上游把 `type_only` 开始用于 ptr 传播），错误就会静默出现。正确形态是把
arm 拆开：`@resume` / `@cancel` 的 `args[1]`、`@spawn` 的 `args[3]` 用 `ResultInfo.type_only`，
其余 `none`。合并 `arm` 换来的简洁，代价就是丢掉了参数级差异。

### R2-03 / R2-04：`zig fmt` 的规约缺口

两个数：`parser_test.zig` 里 `z_fn` / `z_call` 出现 **0** 次；含 `z_fn` 的 554 个测试文件里
**210** 个不过 `zig fmt --check`。

前者是**规约缺口**：上游把行内的每个语法形式都钉在 `parser_test.zig` 的 `test "zig fmt: ..."`
里（`nosuspend` 就有两条），fork 新增 2 个关键字 + 1 个 AST 节点，却一条都没钉。功能上是对的
（实测渲染无误），但**没有人守**；将来有人动 `Render` 或 `lexeme` 表，没有任何测试会响。

后者是**卫生缺口**：差异全部是纯格式（单行 `ZTaskContext` struct、行尾注释对齐、`.{ 2` →
`.{2`），z 关键字一处没错。但 38% 的比例说明“新测试过 fmt”这条纪律事实上没被执行过——包含
2026-09-29 的测试文件。

**2026-10-25 订正与补充（测量口径）**：上面两个数重测为 **209 / 558**（测试文件长到 558 个）。
更要紧的是工具：**必须用 fork 自己构建的 `work/zig-src/build/stage3/bin/zig fmt`，不能用宿主
0.15.2 的 `zig`**。宿主 fmt 把 `src/` 里的 `Air.zig`、`Sema.zig`、`print_zir.zig`、`z_lower.zig`
报成需要格式化（它想删掉 `@"z_call"` 这类合法标识符上的冗余引号），而 fork 的 fmt 对同样四个文件
**全部通过**——编译器源码本身是 fmt-clean 的。用错工具会得到一个不存在的“源码卫生”缺口；
测试文件那 209 条与它无关，差异就是上面说的单行 `ZTaskContext` 被要求展开、`.{ 2` → `.{2}`。

## 9. 第 2 轮结论

**设计 ok：是，而且是本轮五组里最干净的一组。**

前沿只有一个判断需要辩护：**为什么 `z_fn` 要占一个关键字而不是修饰符或 builtin**。答案是
它要出现在**声明位置**（容器成员、类型位置 `*const z_fn(...)`），而 builtin 无法表达声明；
`z_call` 同理要占一个**表达式前缀位置**并参与优先级。反过来，凡是不需要语法位置的都做成了
builtin（`@yield` / `@task` / `@spawn` / `@resume` / `@cancel` / `@Task`），这个界线划得对。

**port-friendly：好，边界清楚。** 新增语法只碰 10 个文件、+581/−12；其中真正定义方言的是
“2 个关键字 + 1 个 AST 节点 + 6 个 builtin + 10 个 ZIR tag”。`z_fn` 复用 `fn_proto` 省掉了整片
上游遍历的改动；`z_call` 复用 `Call` / `FieldCall` 载荷省掉一整族载荷。ZIR tag 从 u8 扩到 u16
是唯一“上游若变了就要重谈”的地方，而它已经写了 port note（落点问题见 R2-01）。

**逻辑自洽：主链路自洽，边角有两处不自洽。** 主链路是：Parse 让 `z_fn` 与 `fn` 共用节点 →
AstGen 一律用 `main_token` 的 tag 判定 → ZIR 用 `is_z_fn` / `is_z_call` 两个 bit 携带分类 →
Sema 只读这两个 bit。这条链每一环都只有一处判定，没有第二个真相。

边角的两处：R2-02（`AstRlAnnotate` 与 AstGen 对参数 RL 的说法相反）和 R2-03（新语法没有 fmt
规约）。两者的共同点是“不在编译主链上，所以测试与 review 都容易跳过”——这正是需要写下来的
理由。

## 10. 第 3 轮：`src/Sema.zig` 的 22 行删除与语义改写

`Sema.zig` 是全 diff 最大的一块上游侵入（+1,684/−22），但删除只有 22 行。把每一行删除看完，
它们可以归成五处，每处都是“为了让 lowering pass 能问一个问题”。

### 10.1 五处改写点

**① `wantSafetyByMode` 提取（−12 行，两处完全相同）**

`Block.wantSafety` 与 `Block.wantSafeTypes` 各自内联了一遍“Debug/ReleaseSafe → true，
ReleaseFast/ReleaseSmall → false”的 switch，提取成 `pub fn wantSafetyByMode(optimize_mode)`。

这是**中性重构 + 一个导出**：三个调用者的差异被写进了 doc——`wantSafetyByMode` 只是模式那一半；
`Block.wantSafety` 在其上叠 scope override（`@setRuntimeSafety`）与 comptime 短路；
`Block.wantSafeTypes` 叠 scope override 但**不叠 comptime 短路**，因为“union 的 runtime tag 是布局
的一部分，不能取决于类型首次被引用的位置”。最后一句是这个函数存在的理由：lowering pass 没有
`Block`，所以它只能问模式那一半。

**② `resolveValue` 从 `fn` 变 `pub fn`（−0 行逻辑）**

只改可见性，z_lower 需要它。无逻辑改动。

**③ `zirRef` / `zirDeclRef` 拒绝对 z_fn 取地址**

两处各加一个 `isZFn` 判定，报 `cannot take address of z_fn`。`zirRef` 的注释说明覆盖范围：
“decl_ref always matches rl.ref, i.e. the explicit-addressing context; value-taking goes through
`decl_val`, unaffected”——即两个入口合起来恰好盖住了“取地址”，而按值使用不被牵连。

**④ `zirCall` / `analyzeCall` 拦截 z_fn 的普通调用**

`zirCall` 在拿到 `callee_ty` 后、`checkCallArgumentCount` **之前**判定，注释给出了顺序理由：

> the check must precede arity, otherwise the hidden params inflate arity, masking "must z_call"
> as an arity error (0-param z_fns hit first)

这条注释是好的：它记录的是**一个若弄错就难以反推的顺序依赖**。`analyzeCall` 里同一个判定又出现
一次（`operation != .@"z_call" and func_ty.isZFn`），两处入口不同、错误来自同一个
`failZFnOrdinaryCall`，所以文案一致——不是重复的第二个真相。

`zirCall` 里还有一行分流：`if (kind == .field and extra.data.flags.is_z_call) return
sema.zirZFieldCall(block, inst);`——这就是第 2 轮说的 `is_z_call` bit 的消费点。

**⑤ `funcCommon` 的返回类型改写（本轮最深的一处）**

z_fn 的 `FuncType.return_type` **不是**用户写的返回类型，而是 `ActorRet`（`std.ztask` 里的枚举）。
用户返回类型进侧表 `z_fn_user_ret_types`，task 类型进 `z_fn_task_types`。

设计意图写在注释里：“Neither ActorRet nor the task type depends on UserRet, so an inferred
UserRet only defers its own registration”。好处很大：上游所有看 `FuncType.return_type` 的地方
（AIR 类型推导、LLVM 后端、ABI 计算）看到的都是一个合法的枚举类型，**不需要任何 z 知识**。

落地靠 `InternPool.getFuncDeclIes` 的新参数 `func_return_override`：该参数为 `.none` 时行为与上游
完全一致，为 z_fn 时才替换。这是“上游 API 加一个可选参数”式的侵入，而不是改语义。

侧表的键链是三层（`Zcu.zUserRetTypeOf` 的 doc 写得很清楚）：`func_index`（实例或 decl）→ 函数的
`owner_nav` → `generic_owner` 的 `owner_nav`。写入方共七处，分三类：

| 写入点 | 键 | 何时 |
|---|---|---|
| `funcCommon` 的 `machine_ret_ty` 块 | 只 `owner_nav` | 非 inferred，且 `getFuncDecl*` 尚未产生 func_index |
| `funcCommon` 的 inferred 分支 | `func_index` + `owner_nav` | 非泛型的 inferred z_fn |
| `analyzeCall` 的泛型实例分支 | `func_instance` +（有 shadow 时）`shadow_owner` | 泛型实例出生 |
| `zRecordUserRetTy` | `func_index` + `owner_nav` | `has_body` 且非 inferred |

“generic owner 在 declaration tip 只有 nav 可写”是有意限制（doc 写了），所以“只写 nav”不是漏写。
但其中一处是冗余的，见 R3-03。

泛型 + inferred 的情形靠一个 **shadow 实例**：同一个实例化重新 `getFuncInstance` 一次，
`bare_return_type` 换成解析出来的 user payload、`inferred_error_set = true`，该实例**永不被调用或
引用**，只用来托管 error set。注释给了必要性：“Without it the instance EU would leak into the
prologue compare (Air derives .call types from callees)”——即 prologue 的比较直接读
`FuncType.return_type`，如果那不是机器类型，比较就错了。

### 10.2 `InternPool` 的配套改动

- `Key.FuncType.is_z_fn: bool` **同时**进了 `eql` 与 `hash`。两处都必须加，否则 intern pool 会把
  两个不同的函数类型判成相等。这是正确的做法，也是这类改动最容易被漏掉的地方。
- `Key.TupleType.aligns` 新字段，四处同步：`hash`（`sliceAsBytes`）、`eql`（`mem.eql(Alignment)`）、
  `static_keys` 的 `empty_tuple_type`、以及 `Type.zig` 那侧的使用。
  `Alignment` 是 `enum(u6)`（无 padding、1 字节，`none = 63`），所以 `sliceAsBytes` 读到的是
  确定字节，不会把未定义的 padding 抳进 hash。
- `func` 的 `hash` / `eql` 里把 `ty_info.return_type = ip.errorUnionPayload(...)` 改成先判
  `== .error_union_type` 再剥，否则 z_fn 的 `ActorRet` 返回会被当成 error union 去剥 payload。
  两处（hash 与 eql）**必须同步**，它们确实同步了。

### 10.3 `Type.zig` 的四处

- `print` 把 `fn (` 改成按 `is_z_fn` 输出 `z_fn (`。理由写在旁边：actor 位是类型身份的一部分，
  plain fn 与 z_fn 不互相 coerce，所以渲染必须说清楚是哪个。
- 新增 `isZFn`，前置 `zigTypeTag != .@"fn"` 的判定，注释解释了为什么不能省：`InternPool` 的 key
  是 union，不看 tag 就读错字段。
- 新增 `actorAbiHiddenStart(is_z_fn, count)`，把“参数从哪个下标开始是隐藏尾”收成一个函数 +
  一个 `assert(count >= z_hidden_param_count)`，注释说这是“Single definition of a subtraction the
  LLVM backend used to spell out at every site”。
- tuple 的 `abiAlignmentInner` / `fieldAlignmentInner` / `structFieldOffset` 三处读 `declared_aligns`。
  前两处是纯新增（`max` 上声明值）；`structFieldOffset` 改写了旧逻辑，见 R3-01。

### 10.4 拍完后的读数

`Sema.zig` 里 z 相关的新增函数名可以当目录：`zirZCall` / `zirZFieldCall` / `zirZTaskTy` /
`zirZResumeArgTy` / `zirZCtxInitArgsTy` / `zirZYield` / `zirZSpawn` / `zirZResumeCancel` /
`zirZTask` / `zirZDeferDrain`，加上 `zGetActorRetTy` / `zGetTaskTypes` / `zGetTaskInfo` /
`zUserRetTypeOf` / `zRecordUserRetTy` / `zEvalGenericRetTy` / `zGetTaskTypes` 这一组。
后者是本轮真正的复杂度所在：它把“z_fn 的用户返回类型”从上游的 `FuncType` 里抽出来，变成一张需要
四类写入点、三层键链、一个 shadow 实例维持的表。

## 11. 第 3 轮发现

| 编号 | 严重度 | 判词 |
|---|---|---|
| R3-01 | 中 | `structFieldOffset` 的 tuple 分支改写了**零位字段**的处理，影响**所有 tuple**而不只是 z 的；与 `lowerType` 一致，但注释没说清影响面 |
| R3-02 | 中低 | `llvm.zig` 的 `lowerDebugType` tuple 分支仍跳过零位字段，与 `structFieldOffset` 的新口径不同 ⇒ debug info 的成员偏移可能偏小 |
| R3-03 | 低 | `funcCommon` 的 `machine_ret_ty` 块里两对 nav-only put 会被后续路径同值覆写（冗余注册） |
| R3-04 | 观察·好 | `zirCall` 的 z_fn 检查放在 arity 之前，注释记录了“隐藏参数抬高 arity 会把 must-z_call 伪装成 arity 错”这个顺序依赖 |
| R3-05 | 观察·好 | `zGetActorRetTy` 把“`ActorRet` 的变体必须为 `(yielded, done)`”当作 ABI 契约校验，放在按名解析处 |
| R3-06 | 观察·好 | `actorAbiHiddenStart` 把后端多处减法收成一个函数，并带 `assert` |
| R3-07 | 观察·好 | `Key.FuncType.is_z_fn` 同时进 `eql` 与 `hash`；`func` 的 hash/eql 里“只剥 error union”两处同步 |
| R3-08 | 观察·好 | `TupleType.aligns` 用空 slice 保持普通 tuple 零成本；`Alignment` 是 `enum(u6)` 所以 `sliceAsBytes` hash 确定 |
| R3-09 | 观察 | `funcCommon` 只取 task **types** 而不取 task **info**，注释给了理由：完整 info 会跑 context 的 hook 校验，而 hook 自己是 z_fn ⇒ 会自己解析自己 |

### R3-01：`structFieldOffset` 对零位字段的口径变了，而且不只影响 z

旧代码把两类字段归为一类跳过：

```zig
if (field_val != .none or !Type.fromInterned(field_ty).hasRuntimeBits(zcu)) {
    // comptime field
    if (i == index) return offset;
    continue;
}
```

新代码只让 comptime 字段（`field_val != .none`）跳过，零位字段**照常参与对齐**：

```zig
const declared_align = if (declared_aligns.len == 0) .none else declared_aligns[i];
const field_align = Type.fromInterned(field_ty).abiAlignment(zcu).max(declared_align);
big_align = big_align.max(field_align);
offset = field_align.forward(offset);
if (i == index) return offset;
if (!Type.fromInterned(field_ty).hasRuntimeBits(zcu)) continue;  // 零位：不推进 offset，但确实参与过对齐
```

`LLVM` 后端的 `lowerType` 确实先取 `fieldAlignment` 再检查 `hasRuntimeBitsIgnoreComptime`
（`src/codegen/llvm.zig` 的 struct 分支，两者相差约 13 行），所以**新代码与它一致，旧代码不一致**。
就一个含“零位但声明对齐更高”字段的 tuple 而言，旧代码会算出比后端更小的 offset。

问题不在修，而在**注释没说这件事的影响面**：它只写“matching `lowerType`……a frame slot for an
over-aligned zero-sized local is exactly this shape”，读者得到的印象是“为了 z 的帧槽做的对齐”，
而实际上这条路径对**任何** tuple 都生效（`declared_aligns.len == 0` 时 `declared_align = .none`，
但零位字段的 `abiAlignment` 仍会抬高 `big_align`）。

这属于 port 风险：上游若在 tuple 布局上做任何改动，这里是 fork 已经改过的位置，需要重新比对一次，
而注释里没有“上游此处与我们不同”的提示。

### R3-02：debug 信息的 tuple 偏移没跟上

`lowerDebugType` 的 tuple 分支仍用旧口径：

```zig
for (tuple.types.get(ip), tuple.values.get(ip), 0..) |field_ty, field_val, i| {
    if (field_val != .none or !Type.fromInterned(field_ty).hasRuntimeBits(zcu)) continue;
    ...
    const field_align = ty.fieldAlignment(i, zcu);
    const field_offset = field_align.forward(offset);
    offset = field_offset + field_size;
```

`ty.fieldAlignment(i, zcu)` 本身已经含 declared align（`fieldAlignmentInner` 的 tuple 分支改了），
但零位字段的“先对齐、不推 offset”这一步被 `continue` 吞掉了。结果是：一个后面跟着高对齐零位字段的
runtime 字段，`structFieldOffset` 会先 forward 再取值，而 debug info 不会。

后果限于调试信息（成员偏移标错），不影响代码生成，所以定为中低。但它是同一个布局算法在两处的
分叉，与 R3-01 同源，一并记下。

### R3-03：`machine_ret_ty` 块里的两对 put 永远被覆写

`funcCommon` 里 z_fn 的两条后继路径——`inferred_error_set` 分支的 10955–10958、以及 `has_body`
分支的 `zRecordUserRetTy`——都会写 `owner_nav` 键（值相同），所以 `machine_ret_ty` 块里那两对
nav-only put 在任何成功路径上都是多余的。它存在的唯一解释是“在 FuncType 被 intern 之前就有人查”，
而代码里并不存在这样的查询。

不是 bug（值相同、幂等），但它让“侧表到底由谁负责写”变成了四类写入点而不是三类，与
`zUserRetTypeOf` 的三层键链 doc 对不上。属于可清理项。

## 12. 第 3 轮结论

**设计 ok：是，“把 z_fn 的返回类型换成机器类型 + 侧表存用户类型”是本轮最正确的判断。**

它把 z 的语义差异挤到了**创建函数类型的那一刻**，而不是渗透到每一个读 `FuncType.return_type`
的地方。代价是 — 张表、三层键链、一个 shadow 实例，以及四类写入点；收益是 AIR 推导、LLVM 后端、
ABI 计算全部不需要知道 z 的存在。相比之下，“在 `FuncType` 里加一个 `user_return_type` 字段”
会简单得多，但会让上游每一处读返回类型的地方都要选一个。

**port-friendly：中上，但这是全 diff 里最需要小心的一块。**

五处改写里，两处是零风险（`resolveValue` 变 pub、`wantSafetyByMode` 提取等价），两处是“加可选
参数”（`func_return_override`、`is_z_fn` 字段），只有一处（`structFieldOffset` 的零位字段口径）
**改了一个所有 tuple 都走的算法**。既然它已经与 `lowerType` 一致，就该把这个事实写成 port note，
而不是写成“为了帧槽”。

**逻辑自洽：主链自洽，两处分叉。**

主链：AstGen 给 `FuncType.is_z_fn` 位 → Sema 在 `funcCommon` 把它换成 `ActorRet` 返回并把
UserRet 写入侧表 → 侧表通过 `func_instance` / `owner_nav` / `generic_owner.owner_nav` 三层查询 →
z_lower 与后端只读机器类型。这条链每一步都只有一个真相。

两处分叉：一是 tuple 布局（`structFieldOffset` 与 `lowerDebugType`，R3-02），二是侧表的写入点
（四类而不是 doc 说的三类，R3-03）。两者都不是错的，但都是“同一件事有两个说法”。

## 13. 第 4 轮：`src/Air.zig` 的 z tag 族

范围：`Air.zig` +167、`Air/print.zig` +79/−2、`Air/Legalize.zig` +16、`Air/Liveness.zig` +11、
`Air/Liveness/Verify.zig` +6、`Air/types_resolved.zig` +53。全部是加法（除 print 里两行）。

### 13.1 十个 tag，三种身份

十个新 tag 按“谁产生”分三类，这个划分比按名字分更有用：

| 身份 | tag | 谁产生 |
|---|---|---|
| Sema 发射的 pseudo | `z_call` `z_yield` `z_spawn` `z_resume` `z_cancel` `z_task` | Sema（要 z_lower 展开） |
| pass 铺下的标签/跳转 | `z_label` `z_br` `z_condbr` | z_lower 合成，**留给** codegen |
| 无 producer | `z_task_ty` | **无人** |

前两类的区分被写成了两个谓词：`isZResidueTag`（7 个：前一类 + `z_task_ty`）与
`isZPlantedTag`（3 个），`hasZTag` 是它们的并集。doc 把“为什么 codegen 要先问一句”写清楚了：
`Air.Liveness` 把所有这些 tag 当 `unreachable`，所以带 z tag 的 body 根本不应进 liveness。

`isZResidueTag` 的成员顺序**故意不是枚举声明序**，注释给了排序原则：“先 primitive suspension
（`z_yield`），再 `z_call`（它只是囚为内联的 callee 遇到了挂起），然后 spawn 与 driver 构造，最后
`@task()` 的产物”。这是把“报告时先提谁”当设计写下来。

### 13.2 载荷：两个值得学的形状

**`z_call` 不拥有操作数。** 它的载荷是 `ty_pl` + `Call{args_len}` + **一个尾随 word：内层 `.call`
的指令索引**（`Index`，不是 `Ref`）。doc 解释了为什么：“Sema cuts that call out of the block flow,
so no body owns it and callee + args stay in its own argument table: the pseudo-instruction names it
structurally and owns no operand.”

这带来一个普通验证盖不到的洞：内层 `.call` 成了**孤儿指令**（不在任何 body 里，body walk 永远
不会走到）。`Air/types_resolved.zig` 为此单开一个臂，把孤儿重新当一个 call 验证（callee 形状 +
每个 arg 的 ref），注释写明“the pass re-reads callee+args from it, so validate the orphan's shape
and operands here”。这是本轮最好的样板：一个特殊的表示法，配一段专门为它写的验证。

**`ZBr = ZLabel` 别名**，理由一句话：“same label id, one struct means one fewer port alignment”。
`ZCondBr` 才需要自己的结构（两个 id）。

`ZSpawn` 有七个字段，其中 `ctx_value` 与 `init_fn` **互斥**（一方非 `.none` 时另一方为 `.none`），
后面跟可变长度的 `init_args`。两侧（`Zir.ZSpawn` 与 `Air.ZSpawn`）各写了一条 NOTE 说明“同名但不同
阶段、不同载荷”，这是必要的：两个结构确实叫同一个名字。

### 13.3 六张表的一致性

新 tag 必须进入每一个对 `Air.Inst.Tag` 穷尽的 switch。编译器能强制校穷尽性，所以漏改不会静默；
真正的风险在带 `else` 的 switch。本轮逐一核对的六张表：

- `typeOfIndex`：分三组（`ty_pl` 取 ty / `ty_op` 取 ty / noreturn）
- `mustLower`：分三组，每组带理由（静态跳转与 `z_label` 必有 BB 边界副作用；effectful pseudo 必 lower；
  `z_task`/`z_task_ty` 是纯值可跳）
- `Legalize`：全部 pass-through（pass 在 Legalize 之前就已展开）
- `Liveness` ×2 + `Verify`：全部 `unreachable`（有 `codegen.wantsLiveness` 的 `hasZTag` 豁免作为前提）
- `print.zig`：每个 tag 一个写函数，而不是挤进一个通用打印
- `types_resolved.zig`：按载荷形状分组校验，孤儿 `.call` 单独一个臂

### 13.4 一个被借用的上游指令

`Air/print.zig` 的 `writeSelect` 被改了两行：上游打印器直接 `typeOfIndex(inst).childType(zcu)`，
因为 `select` 的结果总是 vector。z 这边改用标量 select 做路由，于是打印器得先判 `zigTypeTag`。

代码里的理由写的是“legal for both Liveness and LLVM, which treat it as scalar”——这是事实，但它
靠的是**上游没有给 `select` 加标量断言**，而不是上游承诺过标量可用。见 R4-02。

## 14. 第 4 轮发现

| 编号 | 严重度 | 判词 |
|---|---|---|
| R4-01 | 中 | AIR 层的 `z_task_ty` 是**零 producer 的死 tag**，被 15 处代码列举，同一事实在 3 处注释里各解释一遍，还有一条单元测试把不可能的状态固化成了规约 |
| R4-02 | 中 | z_lower 用**标量** `select` 做路由，print.zig 为此放宽了上游“select 必为 vector”的假设；这是借用上游指令的未承诺用法 |
| R4-03 | 观察·好 | `types_resolved.zig` 为 `z_call` 的孤儿内层 `.call` 单开验证臂，补上了 body walk 盖不到的洞 |
| R4-04 | 观察·好 | `isZResidueTag` / `isZPlantedTag` / `hasZTag` 三分：两个身份谓词 + 一个并集，且成员按**成因**排序 |
| R4-05 | 观察·好 | `z_call` 不拥有操作数（尾随一个内层 call 的 `Index`），避免重复维护 callee/args |
| R4-06 | 观察·好 | `ZBr = ZLabel` 别名、`mustLower` 三组各带理由、`print.zig` 每个 tag 一个写函数 |

### R4-01：一个没有 producer 的 tag

`z_task_ty` 的 AIR 形态**不存在**。Sema 的 `zirZTaskTy` 直接把 `@Task()` 求值成 interned 类型值，
不发射任何指令；这一点在**三个地方**各写了一遍：

- `Air.zig` 的 tag doc：“No producer remains ... this tag is listed for the shape tables' sake”
- `Air/print.zig`：“Only `z_task_ty` cannot appear: Sema evaluates `@Task()` to an interned type
  value and creates no instruction for it.”
- `Air/types_resolved.zig`：“z_task_ty never reaches the AIR dump ... nothing to check”

但它仍然被列进了 **15 处**：四个 arch 后端（`unreachable`）与 `c` / `llvm` / `aarch64/Select`
的 residue 报告臂、`Liveness` 三处、`Liveness/Verify`、`Legalize`、`print`、`types_resolved`、
以及 `z_lower` 里的五处（`firstResidueTag`、一个 tag 表、两处名单、一条单元测试）。

最直接的问题在测试（`src/z_lower.zig`）：

```zig
const prologue_only = [_]Air.Inst.Tag{ .arg, .z_task_ty, .z_task };
try std.testing.expectEqual(Air.Inst.Tag.z_task_ty, firstResidueTag(&prologue_only).?);
```

它构造了一个**不可能出现的 tag 数组**，并断言“会先报 `z_task_ty`”。而上一行测试的注释说
“`z_task`/`z_task_ty` are prologue artifacts the emitter rewrites”——`z_task` 确实是（Sema 在
prologue 发射），`z_task_ty` **不是**。“两个词并列，一个真一个假”就是这条发现的全部。

按“不留死能力”的纪律，这里应该删：AIR 层的 `z_task_ty` tag、六张表里的对应臂、`firstResidueTag`
的 `task_only` 分支里的 `z_task_ty`、以及那条断言（改成 `z_task`）。代价是十几处机械改动 + 全量
四腿；收益是消除一条永远不可达的 residue 报告路径、一个假规约、三份重复解释。

### R4-02：借来的标量 select

z_lower 用 `select` 做标量路由（少于两种候选时选一个），而 `select` 在上游的语义是向量的逐元素
选择：只有 `typeOfIndex` 返回 vector 时，`childType` 才是元素类型。打印器为此改成先判 tag，
注释说“legal for both Liveness and LLVM, which treat it as scalar”。

这句话是真的：LLVM 的 `select` 指令本身就支持标量，Liveness 不关心。但它靠的是**上游没写断言**，
不是上游承诺支持。一旦上游给 `select` 加“必须为 vector”的断言或合法化（这类检查在上游是会加的），
z_lower 会碎，而碎的位置是一个看起来无关的寄存器分配前置步骤。

这是本档里第一处“fork 依赖上游的未声明宽容”。两个处理方向：要么在 `Air.zig` 的 `select` doc 旁
记一句 port note，要么 z_lower 换一个不借用的形式（`z_condbr` 已经是现成的静态跳转）。

## 15. 第 4 轮结论

**设计 ok：是，而且“residue / planted”这个二分是本轮最好的抽象。**

它把一个容易溜走的语义区分（“这个 tag 是没改完的残留” vs “这个 tag 是故意留给后端的”）变成了
两个可以调用的谓词，于是三个问同一问题的位置（z_lower 的 reporter、它的成功路 assert、后端的
backstop）拿到的是同一个答案。`hasZTag` 再把两者合成一个“这个 body 不该进 liveness”的判断，
与 `Liveness` 里的 `unreachable` 配对，前后一致。

**port-friendly：好，但有两处需要 port note。**

十张表都加了臂，编译器强制的穷尽性使得“漏改”不可能静默；风险集中在两处：`z_task_ty` 这个死
能力（R4-01，越早删越便宜）与借用的标量 `select`（R4-02，一支 port note 就够）。

**逻辑自洽：主链自洽，一处不自洽。**

主链：Sema 发射六种 pseudo → z_lower 展开并留下三种 planted → codegen 只看到 master 指令与三种
planted。这条链的每一环都能用谓词验证。

不自洽的就是 R4-01：三处注释说“它不会出现”，而七处代码把它当可能出现的东西处理。这不是矛盾
（代码更保守），但保守在这里没有对象——它是“不敢删”而不是“防万一”，因为没有任何路径能产生它。

## 16. 第 5 轮：`src/codegen/llvm.zig` 与五个后端 backstop

范围：`llvm.zig` +313/−28、`codegen.zig` +9/−1、`c.zig` +6、四个 arch 后端各 +4~6、
`aarch64/Select.zig` +14。这是全 diff 里唯一“拿掉一个上游能力”的地方。

### 16.1 deliveness：把一个上游不变量变成可选

`FuncGen.liveness` 从 `Air.Liveness` 变成 `?Air.Liveness`，`wantsLiveness` 多了一个 `air` 参数：

```zig
-stage2_llvm => true,
+.stage2_llvm => !air.hasZTag(),
```

理由链条完整：`Air.Liveness` 把十个 z tag 全当 `unreachable`，所以带 z tag 的 body 不能进去；
于是“有没有 liveness”从一个事实变成了一个变量，六处使用点要逐个处理：

- `fgIsUnused(fg, inst)`：`liveness orelse return false`（不省）
- `canElideLoad`：`liveness == null` 时直接 `return false`（不省拷贝）
- `airCall` 与另外两处：`self.liveness.isUnused(...)` → `fgIsUnused(self, ...)`

取舍是对的：liveness 要建模 CFG，而 z 的 flat label CFG（`z_label`/`z_br`）不在它的模型里；
与其教它认识新 CFG，不如关掉它并倚 LLVM 自己的 DCE。代价是 z_fn body 失去了死代码消除与 load 拷贝
消除——一个可以从字面上赏析的代价（每条指令都发射）。

### 16.2 planted label 的 lowering

三个指令的 lowering 加起来不到 40 行，但有一个不显然的点：**前向跳转**。body 按 walk 顺序发射，
一个 `z_br` 可能先于它目标 `z_label` 被碰到，所以 BB 必须**懒建**：

```zig
fn zGetLabelBlock(self: *FuncGen, id: u32) !Builder.Function.Block.Index {
    if (self.z_label_bbs.get(id)) |bb| return bb;
    const bb = try self.wip.block(0, "ZLabel");
    try self.z_label_bbs.put(self.gpa, id, bb);
    return bb;
}
```

`airZLabel` 分两种情况：未终止的块要 `br` 进 label 块（fall-through 也是一条边，`incoming += 1`）；
已终止的块只移 cursor（这个 label 就是前面那条静态跳转的目标，不再发新分支）。

### 16.3 terminator 之后还能有 label

上游 `genBody` 的每个 terminator 臂都 `return`（终止符之后不可能有指令）。但 pass 把合成工作铺在
`z_label` 后面，所以 z_fn 的 body 里 terminator 后面允许跟 `z_label`。

处理是一个三行小函数，在 **12 个 terminator 臂**里各调用一次：

```zig
if (self.zTerminatorFollowedByLabel(air_tags, body, i)) continue;
return;
```

函数本身对 plain fn 直接 `return false`（保留上游的静默停止，不去看），对 z_fn 则是：后面是
`z_label` 就继续，**其他任何东西都 panic**。后半个决定是对的：静默停止会把 pass 铺下的指令丢掉，
而那只会以“未终止的基本块”的形式在 LLVM 里报出来。

### 16.4 actor ABI 的入口只有一行

一个 z_fn 的 ABI 只传尾部三个隐藏参数（用户参数由 callee 从帧里读），而 prototype / 实参填充 /
`airCall` 三处消费者共享同一个迭代器，于是一个赋值就够：

```zig
const z_skip = Type.actorAbiHiddenStart(fn_info.is_z_fn, fn_info.param_types.len);
return .{ ..., .zig_index = z_skip, ... };
```

这是第 3 轮 `actorAbiHiddenStart` 的消费点，注释一句话交代了为什么三处会自然一致：
“zig_index jumping is the narrowing; all consumers (lowerTypeFn/args fill/airCall) naturally agree”。

### 16.5 tuple 对齐的三处配套

`lowerType`、常量字面量与 debug 信息三处把 `abiAlignment(field_ty)` 换成 `fieldAlignment(i, zcu)`，
因为后者才含 declared alignment（第 3 轮的 `TupleType.aligns`）。三处注释各自说明了它的必要性
（“LLVM lays out the padding below the same way”、“the constant's padding has to line up with the
struct type it is parsed against”、“the debug member offsets must read it through `fieldAlignment`
too”），但它们与 R3-01 / R3-02 是同一个故事的两半，见那两条。

### 16.6 五个后端只留了 backstop

`x86_64` / `riscv64` / `sparc64` / `wasm` / `c` / `aarch64-Select` 六处各加一个以 `unreachable` 收尾
的 tag 名单，**注释逐字相同**：

```
// z-pass: unreachable here. Residues are reported or already expanded; the planted
// `z_label`/`z_br`/`z_condbr` are the pass's flat CFG, implemented by LLVM alone
// (this build compiles every other backend out).
```

这六处**永远不会执行**：`dev.env == .llvm_only` 已把这些后端编译掉了（第 1 轮的四层结构）。
它们是“编译期排除 + 运行期兜底”的双保险，与 R4-01 的 `z_task_ty` 交叉（六处名单里都有它）。

## 17. 第 5 轮发现

| 编号 | 严重度 | 判词 |
|---|---|---|
| R5-01 | 中 | `airSaveErrReturnTraceIndex` 对 `err_ret_trace == .none` 返回 0（“per spec”），而相邻的 `airErrReturnTrace` 保留 `assert` 并说“a miss is a real mismatch”——同文件对同类缺失两种说法，且这条路径是 deliveness **首次打开**的 |
| R5-02 | 低 | 源码注释里的 `(review section 8)` 与 `(per spec)` 是裸文档引用，无法解析，`check-source-doc-refs.py` 也看不见（与 R2-01 同族） |
| R5-03 | 低 | 同类“内部不变量违反”在 z_lower 是 `ice(...)`（有体系与日志 scope），在 `llvm.zig` 是裸 `std.debug.panic` |
| R5-04 | 中低 | `zTerminatorFollowedByLabel` 的 **12 处**调用是无门的机械重复：上游新增一个 terminator 臂时不会想到要加这一行 ⇒ 静默截断 |
| R5-05 | 低 | 注释说 `.switch_dispatch` 是“the one no-return arm that does not consult”，实际有**三个**（`.br`、`.repeat`、`.switch_dispatch`）；前两个被 z_lower 重写成 `z_br`，理由成立但没写 |
| R5-06 | 低 | 六个后端的 backstop 是逐字相同的注释 + 同一份 tag 名单；连同 `Liveness` ×2 与 `Verify` ×1，**同一个不变量有 9 处**描述 |
| R5-07 | 观察·好 | `iterateParamTypes` 一行 `zig_index = z_skip` 让三处消费者自然一致 |
| R5-08 | 观察·好 | `zTerminatorFollowedByLabel` 对 plain fn 完全不看（保留上游静默停止），对 z_fn 用 panic 而非静默丢指令 |
| R5-09 | 观察·好 | deliveness 把可选 liveness 收进两个小函数，每处标 “conservatively correct”，剩下的交给 LLVM DCE |
| R5-10 | 观察·好 | `wantsLiveness` 的 doc 说清了“plain function 只在分析已失败并留下 z tag 时才发生” |

### R5-01：同一个文件里两种“缺失”

这两条指令相邻，缺的也是同一个东西（`err_ret_trace`），但处理相反：

```zig
fn airErrReturnTrace(...) !Builder.Value {
    // ... keep the assert: a miss is a real front-end/back-end mismatch, not a pruning artifact.
    assert(self.err_ret_trace != .none);
    return self.err_ret_trace;
}

fn airSaveErrReturnTraceIndex(...) !Builder.Value {
    ...
    if (self.err_ret_trace == .none) {
        // z-pass deliveness: under the old pruning this instruction always died before
        // ever emitting; now take the 0 road per spec.
        return o.builder.intValue(field_llvm_ty, 0);
    }
```

左边说“缺失就是前后端不一致，要炸”；右边说“缺失就写 0”。注释自己承认了原因：
**这条路径以前不可达**，是 deliveness 把它打开的（旧 liveness 把这条指令 prune 掉了，所以
`err_ret_trace == .none` 的 z_fn body 从没发射过它）。

真正的问题不是写 0 还是 assert，而是**为什么一个 z_fn 会发射 `save_err_return_trace_index` 却没有
trace**。两种可能：要么它不该发射（前端 bug，应该 assert 抓），要么“没有 trace 但可观测”是合法
状态（那 doc 应说明何时成立）。现在的注释用“per spec”盖过去了，而“spec”是一个裸词。

这是本档里唯一一处“新打开的可达路径用一个常量堆了过去”的地方，值得在下一轮动它之前先回答上面
那个问题。

### R5-04：12 处无门的重复

```zig
.br              => return self.airBr(inst),
.repeat          => return self.airRepeat(inst),
.switch_dispatch => return self.airSwitchDispatch(inst),
.cond_br         => { try self.airCondBr(inst); if (self.zTerminatorFollowedByLabel(...)) continue; return; },
.switch_br       => { ... }   // 同样 3 行
...
```

12 个臂里各插一行 `if (...) continue;`。这个写法保持了上游“每臂 return”的骨架（局部 diff、易读），
代价是它是一条**没有门的规则**：上游将来新增第 13 个 terminator，编译器只强制那个臂存在，
不会提醒它需要这一行，而后果是静默截断（pass 铺下的指令不发射）。

把 12 处合成一个 wrapper 会改动上游 `genBody` 的控制流骨架（每臂从 `return` 变成 `return wrapper()`），
不是中性重构。成本更低的防锉是**让它可计数**：在 `zTerminatorFollowedByLabel` 的 doc 里写清
“每个 terminator 臂都必须调用它，共 12 处”，以后 `grep -c zTerminatorFollowedByLabel` 就能与
`Air` 的 terminator 数量对账。

### R5-05：一句“the one”实际是三个

```zig
// z-pass: the one no-return arm that does not consult `zTerminatorFollowedByLabel`.
.switch_dispatch => return self.airSwitchDispatch(inst),
```

但紧接在上面的 `.br` 与 `.repeat` 也是直接 `return`，没调用。它们不需要调用的理由是成立的——
z_lower 把 `br` / `repeat` 重写成 `z_br`（`structuralRefTag` 的三个成员里就有它俩，见 D129/D131）——
但注释写的是“the one”，读者会得到两个错误印象之一：其他两处是遗漏，或者只要照顾
`switch_dispatch`。

## 18. 第 5 轮结论

**设计 ok：是，而且 deliveness 是本档里最诚实的一个取舍。**

它没有假装“给 liveness 加一点对 z CFG 的理解”，也没有把 `Air.Liveness` 改成“能识别十个 z tag”
（那会让一个只存在三周的 CFG 形状污染一个上游分析）。它做的是：把“有 liveness”变成一个可选的
事实，在六个使用点写清楚退化语义，剩下的交给 LLVM。代价明码标价——z body 的每条指令都发射。

**port-friendly：中上。** 除了 tag 名单与三个小函数，真正的改动只有两处：`liveness` 变可选
（六处使用点）与 `wantsLiveness` 加一个参数。planted label 的 lowering 是一个自包含的
~80 行块，它不往上游的任何数据结构里塞东西。

**逻辑自洽：六处新发现里有三条指向同一个模式——“局部改了，但没说清影响面”。**
R5-01（新打开的可达路径用常量堆）、R5-04（无门的 12 处重复）、R5-05（“the one” 实际三个）
都是同一个毛病：改动本身合理，但下一任读者拿不到足够信息去判断“我改上游这里时会不会碎”。
本轮的三条正面判词（R5-07/08/09）则恰好相反：它们把“为什么这样就够”写在了代码旁边。

## 19. 第 6 轮（一）：帧、任务头与三道守卫

前五轮读的是“对上游改了什么”。第六轮换问题：这 10,443 行自己是否自洽。按职责簇分五段，
每段 1,200–2,900 行；不再重审台账已关闭的 D 项。

本段（S1，L1–1583）是**基础设施 + 字节布局**：`ice`/`gateFail`/`assertAlways` 三道守卫、
`BodyRef`/`Borrow` 借用体系、`TaskHead`、`FrameLayout`、`emitTerminalSequence`、`zLowerFnBody`。

### 19.1 三道守卫，每一道都写了“为什么不用更省事的那个”

三个函数、共 40 行 doc，写了三道不同的爆炸等级：

- **`ice`**（41 处）：表格读错或活句柄下回滚。理由：“continuing would risk a silent miscompile,
  which is strictly worse than refusing to compile”。
- **`gateFail`**（20 处）：门保证过但改写后可能失效的不变量（“drain range vanished under a
  rollback”、“splice position not in its body”）。理由不选 `unreachable`：“`unreachable` is
  undefined behavior in a Release-built compiler (the guard can be optimized away and execution
  continues with garbage), while the pass's safety net must never depend on how the compiler itself
  was built”。
- **`assertAlways`**（18 处）：pass 自己必须维持的不变量。理由不选 `debug.assert`：后者“is stripped
  without runtime safety”。

第三道的用法有严格的偏好声明：“Prefer `gateFail` where the bad path is unreachable by
construction (value positions, `orelse`, `else =>`) and the value must still be produced.”

读数支持这套体系真的在用，不是摆设：`assertAlways` 18 处里有 **14 处在 `FrameLayout`**，
`gateFail` 20 处全部落在“改写后找位置”与“回滚”上，`ice` 的 76% 在 S1 的布局计算里。
边界很清楚：**算错 = ice，认不得 = decline，门保证 = gateFail**。

对比第 5 轮的 `llvm.zig`：那边对同类“内部不变量违反”用裸 `std.debug.panic`（R5-03）。
同一棵树上两种纪律，这是本档里最清楚的一条“成熟度不均匀”。

### 19.2 `FrameLayout`：14 个断言 + 一个说清了“为什么必须 always-on”的 doc

`audit` 的 doc 是这一轮最值钱的一段：

> Every frame field index the body reads is derived from these numbers, and the frame-byte census
> slices the slot list by them, so **a boundary that disagrees with the list is a silent mis-offset
> rather than a visible failure** -- an always-on check, not a debug one.

断言分两层，不重复：**增量断言**在 `advance`/`appendPc`/`appendChild`/`childSlot`（“哪一步错了”），
**整体断言**在 `audit`（“整体错了”），后者只在构造完成时与 `emitPlan` 前各调一次，不是每次
append 都调。

### 19.3 `TaskHead`：四重验证，且论证了“为什么这不是拒降”

`resolve` 的 doc 两句话交代了两层设计：

> Nothing is trusted by position: every reserved field is resolved **by name** and compared against
> the layout constant the emitter encodes, its type is checked against the AIR the emitter builds
> for it, and the state variants are proved to sit in the order the tag constants name.
>
> A mismatch panics. The head type is declared by this compiler's own `lib/std/ztask.zig`, so no
> user program can move a field [...] **declining would report "not supported yet" against code
> that is not the one at fault**.

第二句是判词级别的理由：拒降会把责任指向用户代码，而错的可能是两个编译器文件不一致。
同一个判断在 `assertPrologueSeeded` 里又出现一次（“panic rather than decline, because a decline
would hide the broken prologue behind the fallback lowering”）。

### 19.4 `zLowerFnBody`：75 行注释面对 100 行代码

入口函数前有一段 75 行的注释（两相顺序、为何 spawn 属第二相、为何 prune 过的 branch 仍要进第二相、
为何混用是 ice 而不是拒降）。密度高，但没有一句是复述代码：每段都在解释一个“看上去可以更简单的
做法为什么不行”。其中最具体的是 `z_ctx_validated` 的检查为何只查存在性而不查身份：

> Presence only here: the identity is compared at the two places that spell the shape out [...],
> because deriving the type from the task type's field table does not work on every path (an
> inferred-error-set spawn re-enters body analysis while that instantiation is still being resolved).

## 20. 第 6 轮（一）发现

| 编号 | 严重度 | 判词 |
|---|---|---|
| R6-01 | 中低 | `zLowerFnBody` 两次扫“全表”的语义正确，但它依赖的上游前提**一字未写**：`sema.air_instructions` 只含当前 body（证据在跨文件的 `PerThread.zig` 里）；前提一变，六计数器会误报 ice、residue 检查会看到别的函数的 pseudo |
| R6-02 | 低 | `FrameLayout.audit` 的 doc 声称 `param_count` **精确**计数 param 槽，但代码只有 `after_params <= len`（上界）；`param_count` 偏小且无 locals/spills/child 时全部断言通过——正是 doc 要防的 silent mis-offset |
| R6-03 | 低 | `assertPrologueSeeded` 只认“字段指针的基址就是 `base`”一个形状；若 prologue 将来经中间指针写，它不会漏报而是**误报 ice**，而这个前提也没写 |
| R6-04 | 观察·好 | 三道守卫的 doc 各写了“为什么不用更省事的那个”（`unreachable` 在 Release 编译器里 UB、`debug.assert` 无 safety 被剥、63 槽以上 shift UB） |
| R6-05 | 观察·好 | `TaskHead.resolve` 四重验证（名字 / 位置常量 / 类型 / 变体序）＋“为何是 panic 而不是 decline”的论证 |
| R6-06 | 观察·好 | `assertPrologueSeeded` 把“靠散文论证的覆盖”变成了机器检查；`audit` 的 doc 说清了“为何必须 always-on” |
| R6-07 | 观察 | 断言密度：10,443 行里只有 **5 个**运行期 `std.debug.assert`，而 `ice` 41 / `gateFail` 20 / `assertAlways` 18。选择正确，代价是 RF 构建里布局不变量完全托在 `ice`/`assertAlways` 上 |

### R6-01：一个未写明的跨文件前提

```zig
const tags = sema.air_instructions.items(.tag);
for (tags) |tag| { ... record.z_call_count += 1; ... }
...
if (record.z_call_count < record.z_spawn_count) ice("z_spawn without its synthesized z_call in the body", .{});
if (record.z_yield_count > 0 and record.z_call_count > record.z_spawn_count) {
    ice("z_fn body holds both a source z_call and @yield ...", .{});
}
```

这两条 ice 说的是“**body**”，而循环看起来在扫**整个编译单元**的指令表。按字面读，
只要一个文件里函数 A 用 `z_call`、函数 B 用 `@yield`（都合法，`tests/mixed-yield-zcall-defer-cross.zig`
正是这个形状），就该误报。它没有，因为：

```zig
// src/Zcu/PerThread.zig, analyzeBody 返回路径的 defer
try z_lower.zLowerFnBody(pt, func_index, &sema, .{ ... });
defer {
    sema.air_instructions = .empty;
    sema.air_extra = .empty;
}
return .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
```

Sema 的 AIR 表是 **per-body 工作区**，返回时被 move 并置空。所以“扫全表”等于“扫本 body”，
两条 ice 的措辞正确。

问题只在于：这个前提让你花了时间怀疑它，而 `z_lower` 里**没有一句话**交代。
它属于“借用上游不变量”的第二例（第一例是 R4-02 的标量 `select`），但可以一行注释就关上：

> `sema.air_instructions` holds this body alone -- `Sema.analyzeBody` hands the tables over and
> empties them on return -- so a scan of the table is a scan of the body.

### R6-02：doc 声称的等式，代码只查了上界

`audit` 的 doc：“`param_count` counts **exactly** the param slots that follow the pc slot”。
代码的全部相关断言是：

```zig
const after_params = self.pc_end + self.param_count;
assertAlways(after_params <= len, "frame layout boundaries run past the slots");
```

上界有了，等式没有。`param_count` 偏小且 `has_locals`/`has_spills`/`has_child` 全为假时，
剩下的断言（`local_start == 0`、`spill_start == 0`、`child_start == 0`）全过，
而帧的 param 区被截短——正是这份 doc 自己说要防的 silent mis-offset。

可查性也差：`FrameLayout` 只记 `local_start`，没有 `param_start`，所以“实际 param 槽数”
事后不得而知。两个方向：在 `appendParam` 里维护一个计数器并断言等式，或把 doc 从“exactly”
降级为“至少”。前者更符合这份 doc 的精神，代价是多一个字段。

## 21. 第 6 轮（一）结论

**这一段的成熟度明显高于前五轮读过的任何一部分。**

三道守卫的 doc 是本档里唯一把“为什么不用更简单的做法”逐个写下来的地方，而且写的是**语言级别的
陷阱**（`unreachable` 在 Release 编译器里的 UB、`debug.assert` 在无 safety 时被剥、`n << 64` 的
shift UB），不是风格偏好。`TaskHead` 与 `assertPrologueSeeded` 各有一句“为什么这里必须 panic 而不能
拒降”，理由都是同一个精准的判断：拒降会把责任指向错误的代码。

**逻辑自洽：主链自洽，三条缺口都在“检查写了，但没盖到底”。**
R6-01（局部与全局的等价靠跨文件前提）、R6-02（doc 说 exactly、代码查上界）、
R6-03（检查器的适用形状没写）。三条都不会错编译，但每一条都能让下一个人花半小时怀疑代码。
这与第 5 轮的结论惊人地一致：**改动本身都对，缺的是把影响面说出来**。

## 22. 第 6 轮（二）：诊断、走查与普查

本段（S2，L1584–3555）四个主体：拒降报文出口（`reportDeclineAtSource`）、
AIR 操作数走查器（`Walker`，636 行）、comptime 反射门（`collectUnenumerated`/`mentions`）、
体树普查（`Survey`，286 行）。

### 22.1 五种报文形态，一份声称统一的 doc

`reportDeclineAtSource` 的 doc 说：“the location, the severity and the message are decided here,
**so every decline the pass reports reads the same way**”。分支实际给出的是三种句型：

| 分支 | 报文 |
|---|---|
| `.survey(fits_*)` | `z pass could not lower z_call (fits_try)` |
| `.emit_shape(step)` | `z pass could not lower z_call (body-walk-br-join)` |
| `.plan_audit(reason)` | `z pass could not lower z_call: <一句话>` |
| `.spawn_shape` / `.drive_shape` | `z pass could not lower z_call: spawn_shape` |
| `.survey(nest_depth)` | `z pass could not lower z_call: control-flow nesting deeper than N levels is not supported` |
| `.walk_unsupported(tag)` | `z pass could not lower **this function**: unsupported instruction break_inline` |

`.walk_unsupported` 的主语换掉是有理由的，而且写了：“The construct is the subject here, not a
residual pseudo-instruction: naming the untouched one would point the user away from the instruction
the walk could not rewrite.” 但 `.survey(fits_*)` 与 `.spawn_shape`/`.drive_shape` 都是“裸枚举名”，
一个用括号一个用冒号——而 `emit_shape` 的注释恰好声明了“The wording matches the survey case
above: what stopped, in parentheses”，说明括号形式是有意选定的。

于是本轮的第一个不自洽是：“same way” 是目标，实现只有一半对齐。

### 22.2 D135 只修了一半

上一个弧把 `.emit_shape` 从无载荷变体改成 `[]const u8`，理由是“日志与报文同一变量，用户能看到哪一步
挡住的”。但同一类拒降还有两个变体没有这样做：

```zig
if (skipped.count() != 0) {
    log.debug("decline step=drive-skip skipped={} pseudo(s) keep the baseline", .{skipped.count()});
    declineMark(decline, .drive_shape);   // 无载荷：用户看不到 skipped 多少
}
```

日志里已经有 `skipped=N` 这个具体信息，报文里却只有 `drive_shape` 这个词。
`.spawn_shape` 同形（`declineMark(decline, .spawn_shape)`）。

这不是新 bug，是一个已交付弧的**遗漏项**：同类修正没扫完。

### 22.3 走查器：三层设计 + 一个 comptime 反射门

`Walker` 的 doc 把整个设计说清了：layer-1 按 tag 的 `Air.Inst.Data` 成员**反射**枚举 `Ref` 字段，
layer-2 处理 extras 里的 Ref，未知 tag 返回 `ok=false`。三条约束都写了理由，其中最重的是：

> The declared member is the one **hand-maintained link**: its `Ref` fields are the operand slots,
> `Index` fields name containers, and plain integers are payloads.

这个“手工维护的连接”有一个 comptime 门守着：`mentions` 递归扫一个类型里有没有 `Air.Inst.Ref`，
且它的 `@typeInfo` switch **没有 `else`**：“a kind this version does not know stops the build,
where the decision belongs”。

读到这里就发现门自身的一个缺口：报告容器是 `items: [16][]const u8`，而 `add` 满了就**静默丢弃**
（`if (self.len >= self.items.len) return;`）。同一段代码里，一个检查做到了“未知就停构建”，
另一个检查却在自己的报告环节静默截断。

### 22.4 `Survey`：三个表、两种紧张度

`Survey` 用三张平行表记录 cancel drain：`drain_ranges` / `drain_sites` / `drain_bodies`，
写入点在同一个循环里各 append 一次，读取点是按下标交叉索引：

```zig
for (self.survey.drain_sites.items, 0..) |ref, i| {
    if (ref == site) return self.survey.drain_bodies.items[i];
}
```

这意义上是“下标就是身份”，但**没有任何长度等式断言**。对比同一个文件里的 `FrameLayout`：
那边 14 个 `assertAlways` 把“组边界与槽数一致”围得水泼不入，这边三个按位配对的表只有一条注释。

同一个文件里的两种紧张度，是本轮最直接的“自洽性”证据：**不是没有工具，而是工具没有均匀使用**。

## 23. 第 6 轮（二）发现

| 编号 | 严重度 | 判词 |
|---|---|---|
| R6-08 | 低 | `reportDeclineAtSource` 的 doc 声称每种拒降“reads the same way”，实际三种句型；`.survey(fits_*)` 与 `.spawn_shape`/`.drive_shape` 都是裸枚举名，一个括号一个冒号 |
| R6-09 | 中低 | D135 只把 `.emit_shape` 的日志与报文统一了；`.drive_shape` 的日志有 `skipped=N`、报文只有一个词，`.spawn_shape` 同形 |
| R6-10 | 低 | `UnenumeratedFieldReport` 的 cap 16 满则静默丢弃；同一段的 `mentions` 却做到了“未知 kind 停构建”——门有牙，门的报告容器没牙 |
| R6-11 | 低中 | `Survey.run` 的 `std.debug.assert(parent < body_id)` 守的是本文件自己的拓扑不变量（`addBody` 保证），应走 `assertAlways`；RF 构建里它消失 |
| R6-12 | 中低 | `Survey` 三张 drain 表按下标交叉索引，无长度等式断言；同文件 `FrameLayout` 有 14 个 |
| R6-13 | 低中 | `assert` 前缀覆盖两种失败语义：`assertAlways`/`assertPrologueSeeded`/`assertHookIsLastTouch` 是 ICE（`void`），`assertLowered`/`assertEmitOrder`/`assertChildren` 返回 `bool`/`?T` |
| R6-14 | 观察·好 | `Walker` 三层设计、tag 分组跟随 `print.zig`、“未知泄漏到 else 而非猜”、`read_only` comptime 剪枝让 const 侧结构上不可能写 |
| R6-15 | 观察·好 | `mentions` 的 `@typeInfo` switch 穷尽且无 `else`；“未知 kind 停构建”是“门必须有牙”的教科书形态 |
| R6-16 | 观察·好 | `assertLowered` 的 BFS 注释：“A width bound here would be a shape check in disguise”——解释了为什么不设上限 |
| R6-17 | 观察 | `Survey.run` 的 self-audit 是 O(yields × tags) 的双重循环，而它要证的事实（每个 yield 都进表）可以用一个等式表达；yield 数很小，实际无害 |

### R6-13：六分之三的 `assert`

| 函数 | 返回 | 失败时 |
|---|---|---|
| `assertAlways` | `void` | ICE |
| `assertPrologueSeeded` | `void` | ICE |
| `assertHookIsLastTouch` | `void` | ICE |
| `assertLowered` | `SemaError!bool` | 回滚 → 拒降 |
| `assertEmitOrder` | `SemaError!bool` | 回滚 → 拒降 |
| `assertChildren` | `?ZChildren` | 返回 `null`（调用方 `return false`）|

本文件自己的命名纪律把“assert”当“引擎内部错误”，而这六个函数一半不是。后三个的 doc 都补了
“false = rollback + explicit rejection”，但那只对读 doc 的人有效。这是 AGENTS.md
“用名字表达意图”的直接反例：`assertX()` 让人以为是“必真，否则 ICE”，而实际上可能是“我不确定，
你拒降吧”。

### R6-10：一个能被填满的门

```zig
const UnenumeratedFieldReport = struct {
    items: [16][]const u8 = undefined,
    len: usize = 0,
    fn add(self: *UnenumeratedFieldReport, path: []const u8) void {
        if (self.len >= self.items.len) return;   // 静默丢弃
        ...
    }
};
```

它的 doc 说“The list exists to be reported by the build-time check below”，而调用方是 comptime，
所以 `@compileError` 完全可用。改成溢出即编译错，就把“16 够不够”从隐性假设变成显式约束。
这与 `mentions` 的做法一致：那里的“未知 kind”不是跳过而是停构建。

### R6-11：一个该上而没上的守卫

```zig
for (self.bodies.items, 0..) |*info, body_id| {
    const parent = parentBody(self, @intCast(body_id)) orelse continue;
    std.debug.assert(parent < body_id);
    info.enclosing_loop = ...
}
```

父先于子是本文件 `addBody` 自己保证的（“body ids are assigned parent-first”），完全在 `assertAlways`
的适用范围内（“an invariant the pass itself must uphold”）。用 `debug.assert` 意味着：一个
ReleaseFast 构建的编译器里，拓扑序错位不会报错，只会算出错位的 `enclosing_loop`。
**注意这是本段里唯一一处该上而没上的**，不是一片漫溃；正因如此它是一条明确的修正候选。

## 24. 第 6 轮（二）结论

**这一段的主体设计同样很硬：`Walker` 的三层 + comptime 反射 + 穷尽 `@typeInfo`，是本档里
最严密的一组机器。**

`read_only` 的 comptime 剪枝尤其难得：它不是靠注释说“这里只读”，而是让 const 侧
**结构上拿不到可变指针**（`writableRef`/`writableExtra` 直接返回 `null`）。
`mentions` 的无 `else` 穷尽 switch 是“门必须有牙”的标准答案。

**但六条发现全部指向同一件事：同一套标准没有被均匀使用。**
`mentions` 未知 kind 停构建，`UnenumeratedFieldReport` 满了静默丢弃（R6-10）；`FrameLayout`
有 14 个断言，`Survey` 三张表零个（R6-12）；`assertAlways` 体系存在而 `Survey` 用 `debug.assert`
（R6-11）；D135 统一了 `emit_shape` 的日志与报文，`drive_shape` 不动（R6-09）。

**这不是设计错误，是执行不均。**它意味着修法很便宜：每一条都是“把已有的做法搬到旁边那个
漏掉的地方”，而不是发明新机制。

## 25. 第 6 轮（三）：改写 AIR 与 spawn 的四段展开

本段（S3，L3556–5333）：drive 展开（`expandDrive`）、伪指令位置查找、`BodyRef` 的六个写入器、
`expandResumeOne`/`expandCancelOne`、`SpawnSite`（198 行 struct）与 `expandSpawnOne`。

主题是**改写别人的 AIR 而不弄坏它**。

### 25.1 借用铁律的教科书实现

`writeBodyAt` 的 cond 分支把三步顺序写在注释里，并给出悬垂的具体后果：

```zig
// Reserve the header plus both arms before borrowing anything from air_extra. A slice taken before
// this reservation would dangle once the array grows, and reading it back would splice freed
// memory into the body (debug fills freed memory with 0xAA, an instruction index that names
// nothing). The lengths are values, so sizing the reservation needs no borrow, and every append
// after it is AssumeCapacity.
try sema.air_extra.ensureUnusedCapacity(gpa, @typeInfo(Air.CondBr).@"struct".fields.len + new_then_len + new_else_len);
```

保证办法是：**先读长度（值），再预留，然后全程 AssumeCapacity**。预留后数组不会再移动，
所以随后取的切片与算好的下标永远有效。同一段还补了第二句：“Derived after the last growth below none
follows [...] which cannot move the store, so these immediates stay exact”。

`assertLowered`/`LowerWriter` 里同样的顺序反复出现，但只有这一处把“为什么”和“否则会怎样”
一并写了。

### 25.2 `spliceAtLoc`：把“静默”写成行为后果

```zig
// The locator handed over this pseudo-instruction moments ago and nothing rewrites a body in
// between, so a position that no member matches means that contract broke. Writing the body back
// without the expansion would drop a drive (the task stays suspended) or a spawn (the child never
// starts) in silence, which is the one outcome the pass must never produce.
if (!inserted) gateFail("splice position not in its body");
```

这是本档里“为什么必须 panic”写得最好的一处：它不说“不变量被破坏”，而是说“一张任务将永远挂起，
或一个子任务永不启动”。

### 25.3 `spawnSkip` 族：28 个拒绝点，25 个用源码文本当理由

四个 `inline fn`（`spawnSkipLog` / `spawnSkip` / `spawnSkipSite` / `spawnSkipType`）按返回类型分工，
doc 写得很好：

> A skipped pseudo-instruction is recorded by the caller and left in the AIR, where it surfaces as a
> residual tag [...] **the reason text is the only record of which step refused, so every refusal
> names itself where it happens.**

问题在那个“名字”长什么样。28 处调用里只有 3 处是人类可读的短语，其余 25 处是 **源代码条件文本**：

| 实际传入 | 人类可读？ |
|---|---|
| `"the child registered no frame type"` | ✓ |
| `"the spawn callee is not a function value"` | ✓ |
| `"init_fn and init args disagree"` | ✓ |
| `"if (pseudo_ty.zigTypeTag(zcu) != .error_union)"` | ✗ |
| `"if (sema.air_extra.items[alloc_call_payload] != 3)"` | ✗（3 是什么？）|
| `"if (!(alloc_pos < param_pos and param_pos < zcall_pos and zcall_pos < pseudo_pos))"` | ✗ |
| `"const callee_value = (sema.resolveValue(inner_call_op.operand)"` | ✗ **而且括号不闭合** |

最后一行是证据：字符串是手抄代码抄下来的，而且抄错了。这同时是双真相——条件改了，字符串
不会跟着变。

对比 D135 给 `emit_shape` 的做法（`declineStep(comptime step)` + 短名如 `body-walk-br-join`），
两套风格相差很远，而后者已经被证明可行。

### 25.4 `SpawnSite`：三段契约写在一张 struct 上

它的 doc 把 decode 阶段的边界钉得很死：

> Decoding only reads. Every field here is either a value the synthesis half needs or **an owned
> copy of a span**, because synthesis appends to `air_extra` and an append may reallocate the array
> a borrowed slice points into. A site that does not fit the expansion decodes to `null` before any
> copy is made, **so the refusal path allocates nothing**.

“拒绝路径零分配”这一句不是修饰：`spawnSkipSite` 真的在 `deinit` 之前就 `return null`，
所以 25 个拒绝点都不会泄漏。这是把资源纪律写成了一句可验证的断言。

## 26. 第 6 轮（三）发现

| 编号 | 严重度 | 判词 |
|---|---|---|
| R6-18 | 中 | `spawnSkip*` 的 28 处 reason 里 25 处是源码条件文本（含一处括号不闭合），而 `declineStep` 已证明短名可行；doc 声称这是“唯一记录”，但它只进日志、不进报文，且与代码是双真相 |
| R6-03 | 中（升级）| S1 里判断“将来可能误报”的 store-shaped 检查，在 S3 找到**已经发生的例外**：ctx 通过 `init` call 写，不经过 store，代码用散文论证绕过 |
| R6-19 | 观察·好 | `zGetActorRetTy` 的三段锁（lock-read / unlock-compute / lock-write）避开了“持锁触发分析”；`ActorRet` 的变体序校验（“the declaration order belongs to the ABI contract”）与 `TaskHead` 同一哲学 |
| R6-20 | 观察·好 | `writeBodyAt` 把“预留—借用—AssumeCapacity”的顺序与悬垂后果（0xAA）一并写下 |
| R6-21 | 观察·好 | `spliceAtLoc` 把“为什么必须 panic”写到行为层：一张任务将永远挂起，或一个子任务永不启动 |
| R6-22 | 观察·好 | `SpawnSite` 的三段契约（只读 / owned copy / 拒绝路径零分配），后者是可验证的资源纪律 |
| R6-23 | 观察 | `expandSpawnOne` 里只为读 `z_actor_ret_ty` 加锁，而周围大量 `Zcu` 字段无锁读；核实后无问题（所有读走 `actorRetTyOf` 或同一把锁），但这个不对称本身值得注意 |

### R6-03 的跨段交叉验证

S1 里我说：“若 prologue 将来经中间指针写，`assertPrologueSeeded` 会误报 ice。”S3 给出了证据：
那个“将来”已经是现在。

```zig
// The ctx field counts as seeded when the context type declares `init`: the field is then built by
// the call emitted above rather than by a store, and the guard only reads stores. That call sits
// in this same prologue, unconditionally, so the coverage it checks for the other fields is not
// weakened -- only the way this one field gets written is no longer visible to a store-shaped check.
if (ctx_size > 0 and site.init_fn_ref == .none) {
    head_fields[head_count] = z_task_field_ctx;
    head_count += 1;
}
```

这段代码在诚实地说：“这个检查看不见这一种写”。论证（“同一 prologue、无条件”）是对的，
但它是散文，不是机器。若将来有人把 ctx 的 `init` 调用移出 prologue，这段代码不会报错。

### R6-18：25 个拒绝点，没有一个人话

```zig
if (frame_start + frame_size > std.math.maxInt(u32))
    return spawnSkipSite("if (frame_start + frame_size > std.math.maxInt(u32))");
```

这两个字符串几乎逐字相同，因为一个是代码、一个是拄下来的代码。读者在日志里看到的是
`spawn skip: if (frame_start + frame_size > std.math.maxInt(u32))`，而不是
`spawn skip: frame-too-large`。

这不影响正确性，但它是 D135 判词的直接反例：D135 把“日志与报文同一变量”当双真相消除的手段，
这边又把日志内容变成了“代码的副本”。而且 doc 自己说这是“**只有**一份记录”，
所以改善日志就是改善唯一线索。

### R6-23：一个不对称的锁

`expandSpawnOne` 里：

```zig
const actor_ty = blk: {
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    if (zcu.z_actor_ret_ty == .none) return spawnSkip("...");
    break :blk Type.fromInterned(zcu.z_actor_ret_ty);
};
```

而周围大量 `zcu.gpa`、`zcu.intern_pool` 是无锁读。核实后结论是**没问题**（`Zcu` 的不可变字段不
需要锁，`z_actor_ret_ty` 是惰性缓存所以需要），但这处应当写成疑问而不是记录：
为什么这里不直接调 `actorRetTyOf(zcu)`（它在 3719 与 10137 都是这么用的）？一个已经存在的
封装在第三个调用点被内联重写，是“为什么不一致”的最小例证。

## 27. 第 6 轮（三）结论

**这一段的核心机制是全档最危险的一段代码，也是写得最谨慎的一段。**

它在一个没有借用检查器的语言里改写别人正在用的数组：预留、借用、AssumeCapacity 追加，
三步顺序一步错就是悬垂切片；它要往六个不同形态的容器里插入指令，一个位置算错就是“任务永远挂起”；
它还要保证 25 个拒绝点都不泄漏。这三件事它都做了，而且把“否则会怎样”写在了旁边。

**但它的日志是这套代码里最弱的一环。** 25 个拒绝点把源码条件抄成字符串，其中一处抄错了括号。
这不是大问题，但它是“用代码文本描述代码”的典型病，而且违反两条已有纪律：
AGENTS.md 第 2 节的“不复述代码”，与 D135 刚刚确立的“日志与报文同一变量”。

## 28. 第 6 轮（四）：发射器与它的 comptime 门

本段（S4，L5334–8210，2,877 行，全文件最大的一段）：`LowerWriter`（二十个 `append*` 便利方法 + `appendZSwitchBr`）、`FlatPlan` 的 tag 集合与谓词、`OrderWalk`、一组数据流分析（`spillAnalyze` / `allocStaysOnStack` / `allocUseIsPlainAccess`）、`planBuild` / `planAudit`、以及 890 行的 `Emitter`（`emitStation` 134、`emitSwitch` 128、`emitBody` ~330）。

主题是**分类**：十个 z tag、几十个上游 tag，每一个都必须落进一个可命名的集合，否则发射器不知道怎么处理它。

### 28.1 本档最硬的一组门：六条 comptime 断言

`FlatPlan` 上方有一段 40 行的 `comptime` 块，把 tag 集合之间的关系当成了可编译的断言：

```zig
auditTagSetsDisjoint(&container_tags, &non_register_tags);
auditTagSet(&no_read_tags, &emitted_nothing_tags);
auditTagSet(&emitted_nothing_tags, &non_register_tags);
auditTagSet(&kept_void_tags, &non_register_tags);
auditTagSetsDisjoint(&kept_void_tags, &emitted_nothing_tags);
if (tagIn(&no_read_tags, .dbg_arg_inline)) @compileError("no_read_tags must not hold dbg_arg_inline: the walk reads the value it names");
if (@typeInfo(Air.Inst.Tag).@"enum".fields.len != tag_count) @compileError(...);
```

七条断言，每条都带一句理由，而最后一条是本档最实用的一句：

```
"Air.Inst.Tag now holds {d} tags, {d} when the tag sets were written; place the new tag"
```

上游新增一个 tag，编译停在这里并告诉你“写集合的时候是 262，现在是 263，去放这个新 tag”。
这不是一个“可能有问题”的警告，是一个必须回答的问题。

### 28.2 `registerValue`：为什么用减法

```zig
fn registerValue(tag: Air.Inst.Tag) bool {
    if (containerTag(tag)) return false;
    return !tagIn(&non_register_tags, tag);
}
```

它的 doc 把“为什么不用显式白名单”论证得像一段证明：

> The test is a subtraction because most of the enum produces a value, and `tag_count` fails the build
> when upstream adds a tag, so **a new one cannot fall into this answer unnoticed**. [...] if one ever
> did, the emitted-body walk would refuse the body rather than let a read cross a station without a
> definition. They are not listed above because **a set there earns its place by making a decision
> explicit**.

三层：减法安全（新 tag 默认有值，且 `tag_count` 会先炸）、兜底存在（发射后走查会拒）、列表有门槛（“一个集合只有把一个决定写清楚才配存在”）。

相邻的 `kept_void_tags` 则反过来，主动声明自己的**适用范围**：

> This is not the whole of "laid down without a value" -- `z_yield`, the terminators and `repeat`
> define nothing either -- but it is the group whose `emitBody` arm asserts membership here, so **the
> set names that group rather than classifying every value-less tag**.

这一句直接消掉了“这个集合不完整”这个假问题。

### 28.3 差分审计：拿上游打印器当第二意见

`auditPrintedOperands` 是整个 pass 里唯一的“两个独立实现互相校对”：

> Upstream's printer enumerates an instruction's operands from **its own per-tag table**, so a
> reference it renders as `%N` while the operand walk answers that it does not hold that reference is
> **a walk miss on record**.

实现分两步：渲染一条指令 → 从文本里抽出所有 `%N` → 逐个问走查器“你报过这个引用吗”。
不一致就 `log.err`。三个细节让它可用：

- **防悬垂**：“Rendering a type or a value can resolve it, and resolution can append to the same AIR
  the printer is reading, so the view is re-taken every round and **a length change stops the audit**”。
- **不默认付代价**：`comptime build_options.enable_debug_extensions` + 环境变量
  `ZIG_CO_AUDIT_AIR_OPERANDS`，两层都是默认关。
- **渲染结果被另一个门钉住**：doc 里提到 `check-operand-audit.py` pins the renderings，
  所以“将来某个 tag 静默地被 skip 掉”会被另一个门抓住。

### 28.4 `emitBody`：三层兜底，但门的话没搬过来

`emitBody` 的 `else` 分支不只是一个兜底，它里面还有两层：先拒 `containerTag`，
再按 tag 分别处理 `trap`/`unreach`（铺下并停）、七个 pseudo（拒）、其余（铺下 + spill store）。
注释说：

> The fallback that keeps "every input instruction is answered for" true even for a tag the named arms
> above have never heard of.

而 `check-tag-placement.py` 对这个结构的描述更精确：`non_register_tags` 的每个成员必须在
**自己的臂**或**兜底臂的拒绝名单**里。两种说法不是同一件事：前者说“什么都不会掉”，
后者说“这 24 个 tag 一定有地方去”。

我一度怀疑这个门被数字骗了（因为 `z_spawn`/`z_resume`/`z_cancel`/`z_task`/`z_task_ty` 五个在
`emitBody` 里没有自己的臂，只出现在兜底拒绝名单里），于是去读了门本身：它的 doc 第一句就是
“an arm of its own, **or a name in the fallback arm's refusal list**”，而输出里的 37 = 10 + 24 + 3
也不是按 tag 数能推出来的（一个臂可以覆盖多个 tag）。**门是对的，我的怀疑是错的。**

但这个证伪过程本身就是发现：**门的判据写在门里，没写在被门检查的代码旁**。一个读 `emitBody`
的人不会知道有一条脚本在盯着那五个 z tag。

## 29. 第 6 轮（四）发现

| 编号 | 严重度 | 判词 |
|---|---|---|
| R6-24 | 低 | `emitBody` 的两处 `std.debug.assert(emitsNothing(inst_tag))` / `assert(tagIn(&kept_void_tags, ...))` 检查的是 **comptime 集合成员关系**，写成运行期断言而且在 RF 构建里消失；一条 `inline for` 就能在编译期完成 |
| R6-25 | 低 | `check-tag-placement.py` 的判据（“自己的臂或兜底拒绝名单”）比 `emitBody` 旁的注释精确得多，而代码旁没有任何一句指向那扇门 |
| R6-26 | 观察·好 | 七条 comptime 断言，每条带理由；`tag_count` 不一致时报“写集合时多少、现在多少、去放新 tag” |
| R6-27 | 观察·好 | `registerValue` 的减法论证（三层：默认有值 + `tag_count` 先炸 + 发射后走查兜底）与 `kept_void_tags` 的主动适用范围声明 |
| R6-28 | 观察·好 | `auditPrintedOperands` 差分审计：上游打印器当第二意见，防悬垂、默认关闭、渲染结果被另一个门钉住 |
| R6-29 | 观察 | 我怀疑 tag placement 门按臂数计数有漏，查证后门是对的（两种形态都认）——记录这个证伪过程本身，因为它的副产品是 R6-25 |

### R6-24：一条 `inline for` 就能替掉的两处断言

```zig
.dbg_var_val, .dbg_var_ptr, .dbg_arg_inline => std.debug.assert(emitsNothing(inst_tag)),
.dbg_stmt, .dbg_empty_stmt => {
    std.debug.assert(tagIn(&kept_void_tags, inst_tag));
    try self.body.append(self.gpa, inst);
},
```

`emitsNothing` 读的是 `emitted_nothing_tags`（comptime 常量），`tagIn` 也是 comptime
可求值的。而 switch 的臂已经把 tag 集合写死了，所以这两个断言**根本不需要运行期**：把三个 tag
写进一个 `comptime` 块里 `assertAlways` 等价地检查 `emitted_nothing_tags`，
就能在编译期硬失败，而不是在 RF 构建里静静消失。

这不是孤例，而是与 R6-11 同构：**只要两边都是 comptime 常量，写在运行期就是选错了层次**。

### R6-25：门在门里说话

`emitBody` 的兜底注释解释了“为什么兜底”，但没解释“为什么这七个 tag 必须在兜底名单里”。
真正的原因在 `check-tag-placement.py` 的 doc 里：

> A tag in the set that has no arm falls through to the fallback, which carries an unrecognised
> instruction verbatim to the backend. For a value instruction that is the correct answer; for one
> the pass has already declared it will not keep, **it means the pass believes someone else will
> handle it and nobody was told**.

最后一句是全档里对“静默”最好的定义。它应该在代码旁边。

## 30. 第 6 轮（四）结论

**这一段的门是全档最硬的：七条 comptime 断言把“集合之间的关系”变成了可编译的命题，
而 `registerValue` 的减法论证把“为什么不写白名单”论证成了一个形式证明。**

发射器本体也守得住：三层兜底、借用铁律（“the cursor re-derives the body base on every read”）、
`emitChild` 的 comptime step 拼接、`auditPrintedOperands` 的差分审计。

**两条发现都是“层次选错”，不是“想错”**：R6-24 把 comptime 能定的事实拖到了运行期（还在 RF 里消失），
R6-25 把门的判据留在了门里。加上前三段，第六轮的发现已经聚成一条清晰的规律：

> 这 10,443 行的**判断**几乎都是对的；错的是**发现位置**——把一个不变量写在了不生效的地方
> （运行期的 `debug.assert`、不完整的集合、别的文件里的前提、门里的判据）。

## 31. 第 6 轮（五）：自检、查表与发射终点

本段（S5，L8211–10443）：控制流图与支配区间（`blockTargets` / `dominatorIntervals`，322 行）、
`verifyEmittedBody` + `verifySlotAlign`、`LayoutSignature`、`PlanTables`、`Layout`、`BodyPrologue`、
`emitPlan`。

### 31.1 「在这里拒降」与「在这里 ICE」的分界终于是可读的

`verifyEmittedBody` 的 doc 解释了为什么失败不交给后端：

> The backend reports a broken module **without naming the body**; declining here keeps the failure
> inside the pass, where **the decline itself is the report**.

而同一个文件末尾的 cancel-drain 检查走向另一头：

> A recorded range no guard consumed would leave the scopes the task had entered unrun while the
> task still reports `.canceled`, so this aborts rather than declining -- **a decline would read as
> an unsupported shape instead of the bug it is**.

两句话合起来就是整份 diff 的拒降哲学：**能让报文指向“这个形状不支持”的就拒降，
会让用户以为是“不支持”而实际是编译器 bug 的就 ICE**。

### 31.2 支配区间：把一个 O(blocks × insts) 的集合换成了关系

```zig
// Roads between blocks, built once. The visibility test below asks about a use's block and a
// definition's block for every operand it walks, and **rescanning a block per question is what made
// this check quadratic in the instruction count**.
```

这句注释是性能历史的化石（“what made this check quadratic”），而且它旁边紧跟着两条区间：
每个块只交出自己的 `[lo, hi)`，可见性由支配关系回答：

> Each block hands the walk its own range, so **a use is answered from the same relation the
> materialized set used to hold**.

`verifySlotAlign` 的失败理由同样具体到字节：

> an aligned claim is a lie LLVM acts on, and for a `@Vector` slot it becomes an aligned move that
> **faults as soon as the buffer lands low**.

## 32. 第 6 轮（五）发现

| 编号 | 严重度 | 判词 |
|---|---|---|
| R6-30 | 中 | `decline step=` 的两种形态共存：`declineStep()` 26 处（全在 `Emitter` 内），手写 `log.debug("decline step=…")` **41 处**（散在全文件）。D135 的“step 名进用户报文”只在 `Emitter` 内生效，其余 41 处只进日志 |
| R6-31 | 低 | `emitPlan` 末尾的 cancel-drain 接线检查用线性查表（`for (drains_used)`），site 多时 O(n²)；当前 drains 极少，实际无害 |
| R6-32 | 观察·好 | cancel-drain 接线契约是**两个来源的交叉验证**（计划侧 site 全集 vs 发射侧 `drains_used` 子集），证据是“任务报告 `.canceled` 但作用域没跑” |
| R6-33 | 观察·好 | `verifyEmittedBody` 把可见性从“物化集合”改成“支配区间 + 每块自己的范围”，注释记录了它曾是 O(n²) |
| R6-34 | 观察·好 | 拒降与 ICE 的分界写成两句可操作的话：“the decline itself is the report” / “a decline would read as an unsupported shape instead of the bug it is” |
| R6-35 | 观察 | `emitPlan` 尾部读 `zcu.z_drain_ranges` 时加锁（与 `actorRetTyOf` 同策略），而周围 `run.plan` 无锁——可接受，但“什么时候需要锁”没有一条写下来的规则 |

### R6-30：D135 只盖住了十分之四

D135 把 26 处 `emitBody`/`emitSwitch`/`emitStation` 的失败点收进了 `declineStep`，理由是“双真相消除”。
但全文件现在有 **43 处** `decline step=`，其中：

| 形态 | 数量 | 位置 | mark 行为 |
|---|---|---|---|
| `declineStep()` / `declineStepTag()` | 26 | 全在 `Emitter` | mark 具体 step ⇒ 进报文 |
| 手写 `log.debug("decline step=…")` | 41 | 散在全文件 | 多数不 mark，由调用方 mark 兜底名 |

手写的 41 处分布得很均匀：drive 5、resume/cancel 4、emit-verify 6、PlanTables 6、
BodyPrologue 5、emitPlan 6、order-walk/spill 3、users-index 2、其他 4。

**后果是用户报文只有一个笼统的名字**：例如 `verifyEmittedBody` 的六个失败点各自在日志里
叫 `emit-verify-duplicate` / `emit-verify-dominance` / `emit-verify-slot-align`，但它们全部走到
`lowerBody` 的漏斗 mark `"emit"`，用户看到的是：

```
z pass could not lower z_call (emit)
```

而不是 `(emit-verify-dominance)`。也就是说，D135 建立的“step 名进报文”机制已存在、已验证、
可复用，只是**只给一个 struct 接上了线**。这与 R6-09（`spawn_shape`/`drive_shape` 无载荷）
是同一件事的两个尺度：D135 的弧没有扫完。

修的代价也很清楚：要么把这 41 处也改成 `declineStep`（但其中大多数不是 `Emitter` 的方法，
需要把 `decline` 指针铺到这些函数），要么承认“只有 `Emitter` 内部的失败点名自己”，
把 41 处的手写行降级为纯日志并在 doc 里写明。**当前的状态是两者都不是。**

## 33. 第 6 轮结论

**五段读完，10,443 行的内部自洽性可以概括为一句话：判断几乎全对，位置经常选错。**

三条证据链：

1. **守卫层次选错**：`debug.assert` 用在 RF 会消失的地方（R6-11）、comptime 事实拖到运行期（R6-24）、
   `assert` 前缀名不副实（R6-13）。
2. **守卫覆盖不均**：`FrameLayout` 14 个断言 vs `Survey` 三张表零个（R6-12）；
   `mentions` 对未知停构建 vs 报告容器静默截断（R6-10）；`declineStep` 26 处 vs 手写 41 处（R6-30）。
3. **前提与判据不在现场**：`sema.air_instructions` 是 per-body（R6-01）、
   prologue 检查的适用形状（R6-03）、tag placement 门的判据（R6-25）。

而它的**优点也是同一种形状的**：每一处写得最好的代码，都是把“为什么”和“否则会怎样”写在了用得着它的
旁边——`spliceAtLoc` 的“任务永远挂起”、`writeBodyAt` 的 0xAA、`registerValue` 的三层论证、
`kept_void_tags` 的适用范围、拒降与 ICE 的两句话分界。

**这个对比本身就是结论**：这代码库已经有一套成熟的“把理由写在现场”的写法，
但它只被用了大约一半的地方。剩下的地方不是写错了，而是**没写**。

## 34. 六轮总答

回到开头的三个问题。

### 34.1 z 方言设计是否 ok

**是，而且“最小化”这个方向选对了。**

两个关键字（`z_fn`、`z_call`）只因为需要语法位置才存在，其余六个能力全做 builtin；
`z_fn` 复用上游 `fn_proto` 让上游所有 `fn_proto` 遍历零改动，这是整个 fork 里最重要的
port-friendly 决定；`z_call` 复用 `Inst.Call`/`Inst.FieldCall` 载荷 + 一个 `is_z_call` bit
（`PackedArgsLen` u27→u26），没有新增载荷族。

最深的一个设计决定是 `FuncType.return_type = ActorRet` + 侧表存 `UserRet`（第 3 轮）：
它把 z 差异挤到“创建函数类型那一刻”，于是上游**所有读返回类型的地方**（AIR 推导、LLVM、ABI）
零 z 知识。代价是一张三层键链的侧表与一个 shadow 实例——这是正确的代价。

### 34.2 是否 port-friendly

**中上，且真正需要担心的只有五条。**

硬数据：上游侵入 **+3,598/−124**，改写强度 **3.3%**，真正需要人脑逐行审的改写点 **5 处**，
而其中三处（版本推导、构建、`dev.zig`）恰好是**最可替换**的部分。

需要 port note 的五条（按风险）：

| 编号 | 风险 |
|---|---|
| R4-02 | 用标量 `select` 做路由——靠的是上游没写断言，不是承诺 |
| R3-01 | `structFieldOffset` 的 tuple 零位字段口径改了**所有** tuple 都走的算法，注释只说“为帧槽” |
| R4-01 | AIR 层的 `z_task_ty` 是零 producer 的死 tag，被 15 处列举、4 处注释重复解释 |
| R2-01 | `Zir.zig` 的 port note 引裸文档名，`check-source-doc-refs.py` 看不见 |
| R1-01 | `-Dversion-metadata` 空串守卫三家不对称（一行可修） |

真正的判断是：**上游若改这五个地方，你会知道**（前两条会碎，后三条只是脏）。
反方向的风险更大：上游新增一个 `Air.Inst.Tag` 会停在 `tag_count` 门上（这是设计得最好的一处）。

### 34.3 是否逻辑自洽

**主链自洽；不自洽全部集中在“发现位置”，而不是“判断内容”。**

主链三段都能用谓词验证：Sema 发射六种 pseudo → `isZResidueTag` 识别、z_lower 展开并留下
`isZPlantedTag` 三种 → codegen 只看到 master 指令与三种 planted，`hasZTag` 给 Liveness 一条绕道。

不自洽的形态高度收敛，六轮共 81 条发现里只有四种：

1. **能力死而不删**（R4-01）——唯一的“真死代码”，也是唯一按“不留死能力”纪律应该直接删的。
2. **同一个决定两种说法**（R5-01 的 0 路 vs assert、R5-05 的 “the one” 实际三个、R6-08 的
   “same way” 三种句型）——doc 与实际分岔，而分岔的那边没有门。
3. **同一个工具用了一半**（R6-09/R6-30 的 `declineStep`、R6-10 的静默截断、R6-12 的零断言）——
   修法最便宜。
4. **前提不在现场**（R6-01、R6-03、R6-25、R5-04 的 12 处无门重复）——风险最长远。

第 4 类最值得先动：它不产生错误代码，但每一次都让下一个读代码的人花半小时怀疑。
而本档里那些写得最好的段落（三道守卫的 doc、`registerValue` 的三层、cancel-drain 接线与拒降分界的两句）
证明了**这个团队会写这类东西**——只是没有写满。

### 34.4 一句话

> 这是一个在**判断力**上已经完成、在**守卫分布**上约完成一半的 fork：
> 它知道自己为什么对，但只在大约一半的地方把这件事写下来，
> 而错的那一半里，没有一处是错在想法上。

## 35. 订正记录

### 2026-10-24：`declineStep` 的“只盖住一半”是误读

§23 的 R6-09 与 §32 的 R6-30 都把四十处手写 `decline step=` 读成“D135 只完成了一半”。
按这个判断动手之前先做了逐处清单，结论相反：

| 事实 | 读数 |
|---|---|
| 手写 `decline step=` | 41 处 |
| 其中紧跟 `declineMark` | **1 处**（`drive-skip`） |
| 真正写进 `decline` 的 mark 点 | **9 处** |

也就是说四十处手写日志**本来就不 mark**。报文由九个外层 mark 点决定，而它们按**用户写的构造**
命名（`spawn_shape`、`drive_shape`、`walk_unsupported(tag)`），日志按**编译器内部步骤**命名
（`emit-verify-dominance`、`spill-rewrite`）。两个受众，两个事实，这是设计。

`emit_shape` 之所以携带 step 并且进报文，是因为 `emitBody` 有十八个同类拒降分支，只报类别
无法区分——**不对称有理由，不是遗漏**。

- **R6-30 撤回**（严重度：中 → 不成立）。
- **R6-09 缩小**为真缺陷的一半：`reportDeclineAtSource` 的 detail switch 对 `spawn_shape` /
  `drive_shape` 落 `else => "-"`，于是拒降日志显示 `detail=-`。已修（`ddb0dfa3`）：两个变体加载荷、
  只喂日志；报文用 `@tagName`，所以**报文一字未变**，四腿读数与前一提交逐项相同。

§34.3 第 3 条“同一个工具用了一半（R6-09/R6-30 的 `declineStep`）”因此作废；
而“同一个工具用了一半”这个形态在 R6-10（静默截断）与 R6-12（零断言）上仍然成立。

**教训**：判词“机制只接了一个 struct”来自**数日志行**，而不是**追每一个 mark 落到哪**。
这两者在本档里恰好差了四十处，而这个差距的方向（日志多、mark 少）说明的是分层，不是缺口。

## 36. 处置记录

### 2026-10-24：五条 port note 与一条死 tag

§34.2 列的五条风险，前三条已落到代码里；R4-01 已删；R1-01 仍记账。

| 编号 | 处置 | 提交 | 落点 |
|---|---|---|---|
| R4-01 | **已修** | `aca890a7` | 删 AIR 层死 tag + 9 个后端的 backstop 臂 + 5 处 `z_lower` 列举；`tag_count` 222→221（门验证） |
| R4-02 | **已修** | `d2b3cd97` | `Air.zig` 的 `select` doc 加 port note：借用的是“无人断言”，不是承诺 |
| R3-01 | **已修** | `d2b3cd97` | `Type.zig` 的零位字段注释改成“规则不是 z 特有的，每个 tuple 偏移都走这里” |
| R2-01 | **已修** | `d2b3cd97` | 删 `Zir.zig` 的裸文档引用（判据本来就在代码里） |
| R1-01 | **已修** | `f3d4b1ee` | `build.zig` 拒绝空 metadata（与 `work/build.sh:98` 同口径 fail loudly；实测空串 exit 1） |

### 2026-10-24：P0 批（四条会碎或指错方向的）

| 编号 | 处置 | 提交 | 落点与判词 |
|---|---|---|---|
| R5-01 | **判词下调** | `2afe5201` | 不是语义矛盾：`save_err_return_trace_index` 由 Sema 按**模块级** `error_tracing`＋输入是否可能为 error 发射，trace 的安装按**函数级** `has_error_trace`。两层判断留出窗口，0 是死值。严重度 中 → 低（注释精度） |
| R3-02 | **已修** | `ea50a417` | `lowerDebugType` 的 tuple 分支跟上已改口径：零位字段 forward 但不列出。`lowerType` / `structFieldOffset` / `lowerDebugType` 三处现在一致 |
| R2-02 | **已修** | `876857bc` | `AstRlAnnotate` 拆成三臂：`@resume`/`@cancel` 的 `args[1]`、`@spawn` 的 `args[3]` 用 `type_only`。今天两路碰不到（`nodes_need_rl` 只记 ptr 标记），但两处说法相反是定时炸弹 |
| R1-01 | **已修** | `f3d4b1ee` | 守卫其实在**源头**（`build.sh:98` 一个检查覆盖两个消费点）；缺的是 `build.zig` 自身，补上后空串实测 exit 1 |

R5-01 的调研顺带回答了一个悬了一整轮的问题：**为什么 z body 会发射 `save_err_return_trace_index` 却没有 trace**。
答案是两层判断（模块级发射条件 vs 函数级安装条件）在旧 pruning 下从不相遇，deliveness 全量发射之后才相遇。

R3-02 则推翻了一个预设：以为能写探针验证，实际写不出来——普通 Zig 的零位字段值总是 comptime，
那个分支只有 fork 合成的 tuple 能进。于是这条修复靠“三处口径一致”论证，而不是靠跑一个程序。

### 2026-10-24：P1 批（守卫缺口，六条同一形状）

六条的共同点：**这份文件已经是对的机制，只是没有用到隔壁那个地方**。没有一条是新想法。

| 编号 | 处置 | 提交 | 落点与判词 |
|---|---|---|---|
| R6-02 | **已修** | `fff3f118` | `audit` 的 absent-locals 分支补三条等式（下一组恰好从 params 结束处开始 / 无任何组时 `len == after_params`）——这是唯一能抓到 `param_count` 偏短的判据 |
| R6-10 | **已修** | `fff3f118` | `UnenumeratedFieldReport.add` 溢出改 `@compileError`（调用方是 `comptime` 块 ⇒ 可行；“16 够不够”从隐性假设变显式约束） |
| R6-11 | **已修** | `fff3f118` | `Survey.run` 的 `parent < body_id` 从 `debug.assert` 改 `assertAlways`（这是本段唯一一处该上而没上的，不是一片漫溃） |
| R6-12 | **已修** | `fff3f118` | 三张 drain 表在填表后断言长度两两相等（两张同一个循环填、第三张另起一循环，正是要查的理由） |
| R6-24 | **已修** | `fff3f118` | 两条 `emitBody` 的 `std.debug.assert` 上的 comptime 事实（成员关系）搬进已存在的七断言 comptime 块，RF 构建不再丢；臂只剩动作 |
| R5-04 | **已修**（新门） | `fff3f118` | 11 处无门重复 → 新门 `check-terminator-arms.py`（闸 22 → **23**）：两个半各计数（11 consult / 3 skip），新臂落错半边即红；两方向变异各自红；数字同时写在 `zTerminatorFollowedByLabel` 旁 |

两个数字订正：R5-04 原文写“12 处”，实测 **11 处** consult（另外 3 个 `br`/`repeat`/`switch_dispatch`
是有理由的不 consult）。R5-04 原判词给的修法是“doc 写清让 `grep -c` 可对账”，实际做成了真正的门——
因为“数一个数字”本身无人守，而新臂落错半边的后果是静默截断。

### 2026-10-25：P2 批（判据不在现场，七条全改注释）

| 编号 | 处置 | 提交 | 落点与判词 |
|---|---|---|---|
| R5-02 | **已修** | `f09bf373` | 删掉 `(review section 8)` 裸文档引用（`check-source-doc-refs.py` 看不见这种写法），把 deliveness 的论证写出来；**这是最后一处** |
| R5-03 | **已修** | `f09bf373` | `llvm.zig` 唯一一句 `std.debug.panic` 旁说明为何不用 `ice`：`ice` 是 `z_lower` 的 decline 体系，跨模块拿不到 |
| R5-05 | **已修** | `f09bf373` | “the one” → “one of the three”，并说明 `br`/`repeat` 被重写为 `z_br`、`switch_dispatch` 不被重写 |
| R5-06 | **已修**（注释，非门） | `f09bf373` | `Air.isZResidueTag` 的 doc 写清两集合与 9 处 backstop 的关系。**判词“低”是对的**：漏改会 panic 而非静默，与 R5-04 的静默截断不同——那条要门，这条不要 |
| R6-01 | **已修** | `f09bf373` | per-body 前提（`Sema.analyzeBody` 把表交出去并清空）写在计数器旁，因为它决定两条 `ice` 的语义 |
| R6-03 | **已修**（注释） | `f09bf373` | ctx 豁免的散文改成“前提在 `emitSpawnCtx`”。**否决机器化**：`emitSpawnCtx` 无条件 `appendCall` 到同一个 `out`，机器检查等于复述它已由构造保证的事实 |
| R6-25 | **已修** | `f09bf373` | `emitBody` 兜底补“为何拒绝名单里的 tag 不能走这条路”，并把 `check-tag-placement.py` 里那句 “the pass believes someone else will handle it, and nobody was told” 搬到现场 |

测量插曲：要在 `Air.zig` 写“九处”，正则以 `\.\"z_\w+\"` 匹配时漏了 `@`，第一次数出 7 个；补上后
确认 **8 处列 9 个**（六个后端 ＋ `Liveness` ×2 ＋ `Verify`）、`llvm.zig` 列 **6 个**（planted 三个有真臂）。
`aarch64/Select.zig` 又是第三种形态（trailing comma ＋ `=> unreachable` 单独一行），需单独确认。

### 2026-10-25：P3 批（报文与命名契约，三条）

| 编号 | 处置 | 提交 | 落点与判词 |
|---|---|---|---|
| R6-08 | **已修**（统一报文） | `20a48994` | `.survey(else)` 与 `.emit_shape` 的括号改冒号 ⇒ 现在**真的**只有一种句型（subject ＋ 冒号 ＋ 什么停了），doc 的 “reads the same way” 因此成立。依据：唯一一条 `// error:` 钉文是 `spawn_shape`（本来就走冒号），而 `tests/` 里 8 处注释引用的 `z pass could not lower z_call: emit_shape` **本来就写的冒号**——代码比注释落后 |
| R6-13 | **已修**（重命名） | `20a48994` | `assertLowered`→`checkLowered`、`assertEmitOrder`→`checkEmitOrder`、`assertChildren`→`childrenOf`（第三个根本不是断言，是返回 `?ZChildren` 的解码器）。三个剩下的 `assert*` 全是 void/ICE。命名纪律写进 `assertAlways` 的 doc |
| R6-18 | **已修**（29 处改名） | `20a48994` | `spawnSkip*` 的 reason 从源码条件文本改成症状名（`frame-too-large` 而非 `if (frame_start + frame_size > std.math.maxInt(u32))`）。doc 写清为什么：条件的副本是代码的第二个陈述，两者会漂——与 `declineStep` 同一理由 |

R6-13 的两处意外收获：`check-body-container-lockstep.py` 里写死了 `assertChildren`/`assertLowered`
（重命名后门直接红），`check-glossary-anchors.py` 报 `stale anchor: assertLowered`。
**两个门都按设计工作了**，这就是纪律“重命名要扫全仓”的现场验证。

R6-13 还顺带使本节上方的判词表变成历史：1214/1227 两行里写的 `assertLowered` 现在是 `checkLowered`，
保留原文是因为它是**当时的观察**，而处置记在这里。

### 2026-10-25：P4 批（fmt 规约与卫生，两条）

| 编号 | 处置 | 提交 | 落点与判词 |
|---|---|---|---|
| R2-03 | **已修**（补 5 条测试） | `c5f019c5` | `parser_test.zig` 从 344 → 349 条：`z_fn` 声明、`z_fn` 指针类型、`z_call`、`z_call` 优先级、`z_call` 成员后缀。`z_fn` 只靠 `fn_proto` 的 main token 活着、`z_call` 只在 `renderExpression` 一个臂里，所以往返是唯一能钉住的东西。**变异验证**：让 `z_call` 从错误的 token 渲染 ⇒ 三条测试当场打印 diff 并失败 |
| R2-04 | **已修**（210 个文件） | `29ab7b49` | `tests/` **210 / 559 → 0**，+926/−284，无 token 变化；558/558 仍绿。判词范围外顺手清楚了 `tests-reject`（18）/`tests-probe`（4）：`70b100ff` |

**两个测量陷阱，都值得记**：

1. **R2-03 的跑法**。`zig test` 的 `@import("std")` 解析到 `zig env` 的 `std_dir`，即**构建时的 lib 快照**
   （`work/zig-src/build/stage3/lib/zig/std`）。所以改 `work/zig-src/lib/std/zig/Ast/Render.zig` 再跑
   `zig test lib/std/zig/parser_test.zig`，测的是**上一次构建**——第一次变异“毫无反应”正是这个原因。
   正确跑法两者都要：显式指 lib，且测试文件必须在模块树外（否则 `file exists in modules 'test' and 'std'`）：

   ```
   cp work/zig-src/lib/std/zig/parser_test.zig work/tmp/p4/parser_test.zig
   ./zig test --zig-lib-dir work/zig-src/lib work/tmp/p4/parser_test.zig
   ```

2. **R2-04 的计数**。`zig fmt --check <dir>` 对**目录**会把不可 parse 的文件报成格式问题：
   `tests-reject/rej-call-zmodifier.zig` 钉的就是 `@call(.z_call, …)` 的 parse 失败，fmt 拒绝它，
   于是目录形式 exit=1 而实际 **0 个文件不合规**。诚实的形式是逐文件：
   `find <dir> -name '*.zig' | xargs zig fmt --check`。

两种陷阱同一个形状：**工具默认读的不是你以为的那份东西**，而两者都先给出了“正常”的读数。

### 2026-10-25：P5 批（杂项六条，**28 条 OPEN 全部清零**）

| 编号 | 处置 | 提交 | 落点与判词 |
|---|---|---|---|
| R1-02 | **已修** | `1802fe28` | `CMAKE_CONFIGURE_DEPENDS` 改为 `rev-parse --absolute-git-dir`（此处 `/home/zfl9/zig-co/.git`），并**从两处合并为一处**（两分支各自登记同一事实）。根因：不存在的依赖路径在 CMake 里不是错误，是**静默没有依赖** |
| R1-03 | **已修**（注释） | `a4bd8945` | `error.EmittingLlvmModuleRequiresLlvmBackend` 需要 `use_llvm == false`，而上一行已把该目标判给 LLVM ⇒ 它是 **backstop 不是路径**，但方向一致，留着 |
| R1-04 | **已修**（注释） | `a4bd8945` | `-fno-libllvm -femit-bin` 起草时以为行为一致，**实测才发现**：上游走 self-hosted 后端能编出来，fork 因为那些后端已不存在改报 `EmittingBinaryRequiresLlvmLibrary`。判词只要求“写进注释”，注释因此写的是**两个不同结果**而不是“同一结果早一步” |
| R2-05 | **已修** | `c6cd576b` | `z_call` 臂 10 行复制改为**转调** `astrl.expr(inner, block, ri)` ⇒ 上游改 `.call` 的裁决时这臂自动跟随（原本还有一条 NOTE 在做同样承诺）。保留“非 call 操作数”的保守返回：非法形状由 AstGen 报，不能去注解一个不存在的 call |
| R2-06 | **已修** | `c6cd576b` | 三函数共同的两行提为 `zFnTopOrFail(astgen, node, what)`，`what` 用 comptime 拼进报文；调用方只剩**真正不同的部分**（defer 检查 + 置位，`@task` 则什么都没有） |
| R3-03 | **已修**（删冗余） | `c6cd576b` | `machine_ret_ty` 块的 nav-only 写入被两条后继路径同值覆写。**删除的前提必须查证**：`!has_body && is_z_fn` 不可达——`"z_fn declaration requires a body"` 在 `AstGen.zig:4185` 就拒了。注释把这个前提写在现场，不让下一个读者重推 |
| R6-31 | **已修** | `ca6057a8` | `drains_used` 从 list 改 set：唯一被问的问题是成员资格，用 list 把检查做成 drain 站数的平方 |
| R6-35 | **已修**（注释） | `ca6057a8` | 锁规则本来写在 `Zcu.zig` 三张表的 doc 上，缺的是**边界**：这里锁是因为它是函数里唯一读 Zcu 表的地方，而 `run.plan`/emitter/writer 是本分析私有状态，锁它们不守任何东西 |

**28/28 清零**：P0 四条、P1 六条、P2 七条、P3 三条、P4 两条、P5 六条。P5 里两条（R1-04、R3-03）的处置
靠**实测或查证**才站得住：一条推翻了起草时的假设（行为并不一致），一条找出了删除的**唯一**失败前提。

### 2026-10-25：处置弧的自我 review（19 笔全部复审）

审的是**处置本身**，不是上游 diff：逐笔读 `git diff`，把每条注释里的**可验证声称**都拿去对代码。

| 笔 | 内容 | 结论 |
|---|---|---|
| `ea50a417` | R3-02 零位字段 offset | **核实** `structFieldOffset` 的 tuple 分支确实“先 forward 再 continue”，与 `lowerDebugType` 新分支同形 |
| `876857bc` | R2-02 三臂 | `@resume`/`@cancel` 的 `args[1]`、`@spawn` 的 `args[3]` 与 AstGen 的 `.rl` 对齐 |
| `71061cac` | R1-01 空 metadata | 两个声称实测：`SemanticVersion.parse("0.15.2+ztask.")` → `error.InvalidVersion`；`Builtin.zig:58` 确实是 `catch unreachable` |
| `b84e9c99` | P1 五处 ＋ 新门 | `audit` 的 `else-if` 链**完备**（只约束“第一个存在的组”，因为前面各组宽度为 0；spills 组多槽所以后面只能 `>=`）。门做了变异：把 `.br` 臂改成多行块 ⇒ 门立即 FAIL 并点名缺 `br` |
| `75fb7362` | P3 改名/报文 | 29 个 reason 全是症状名；两处多行改动语义不变；报文统一不影响钉文（70/70 ＋ 注释检查） |
| `c5f019c5` | P4 五条测试 | 已变异验证（`z_call` 从错误 token 渲染 ⇒ 三条红） |
| `29ab7b49`/`70b100ff` | 格式化 232 文件 | **逐文件去空白哈希**：唯一差异是 `control-if-else-chain.zig` 的 switch prong trailing comma（fmt 添加，无语义） |
| `c6cd576b` | P5 三处 | `z_call` 转调传 `ri` 无害（`.call` 臂不看它）；删 machine 块后 `zGetTaskTypes` 由 `zRecordUserRetTy` 调 |
| `1802fe28` | CMake | 登记从两处合一；`GIT_DIR_STATUS != 0` 时无依赖正确（版本号也不会用 git） |
| `a4bd8945` | Config 注释 | 报文实测 |
| `ca6057a8` | R6-31/R6-35 | hash set 的 `deinit`/`put`/`contains` 三处对称 |
| `f09bf373` | P2 注释 | R6-01 的前提核实：`PerThread.zig:3043` 的 `defer` 确实 `air_instructions = .empty` |

**没有发现 bug。** 两处值得记：

1. **我自己的一次误判**。审 `check-terminator-arms.py` 时判定 `DIRECT_ARM` 只认单行是缺口——多行写的 skip 臂会逃逸。实测否决：多行后 `skipping` 集合少一个，门立刻 FAIL 并点名。门比审它的人以为的严。这条留在这里是因为“看起来能绕过的门”必须真的去绕一次才知道。
2. **一处注释不完整**（`ca6057a8` 引入）。`drains_used` 改 set 的注释只讲了渐近收益，没讲 drain 站点今天极少、常数成本反而更高。补上了：这个改动买的是**对的容器**，不是实测提速。

R4-01 的删除证实了 §29 那条“能力死而不删”的判断：删掉之后没任何东西碎，`tag_count` 门把新旧
数字对得清清楚楚，单元测试从断言一个不可能的状态变为断言一个真实的状态。

三条 port note 的共同点：它们写的都是“**读者会误以为这是 z 专用的**”。语法、tuple 布局、
`select` 的标量用法——三处都能被一个只读 z 代码的人闭门造车地验证，而真正的判据在上游。

## 37. 2026-10-26 新增 fork 差异：`lib/compiler/build_runner.zig`

这一处不属于 z 语义，属于 fork 的个性化默认值，但它同样是一条上游侵入，所以记在这里。

| 项 | 值 |
|---|---|
| 文件 | `lib/compiler/build_runner.zig`（+10/−6） |
| 内容 | `Run.summary` 的非 watch 默认 `.failures` → `.all`；`printUsage` 五行把 `all` 标为默认、`new` 标为 `--watch` 默认、`failures` 去掉 `(Default)`；成功路径注释改成事实 |
| 为什么放在这一层 | runner 已拥有完整解析，默认值放在解析终点最小；`build.zig`、`std.Build`、参数注入与自定义 runner 四条路都被逐个排除（见 `docs/discussions/2026-10-26-zig-build-summary-default.md` §5） |
| 钉子 | 新门 `work/tools/check-build-summary-default.sh`（`run-reject.sh` 第 24 道，读三种调用的行为而非源码；变异验证读安装副本那一行即 FAIL） |
| 上游同步要点 | 上游若日后自己改默认值或帮助文本，`check-build-summary-default.sh` 会先红；合并时按 `docs/zpass-port-checklist.md` 处置，不要静默保留两份默认 |

**修改的上游文件 36 → 39**。§1 已按 pin 重测（39 个文件，+3,759/−142）；本节初稿写的“36 → 37”
少了 `lib/std/zig/parser_test.zig` 的 43 行与 `src/Compilation.zig`，订正见 §38。

## 38. 2026-10-26 新增 fork 差异：C/C++ 优化级别映射

同样是 fork 个性化而不是 z 语义，记在这里以免变成无主差异。

| 项 | 值 |
|---|---|
| 文件 | `src/Compilation.zig`（+9/−8）、`src/main.zig`（+9/−0）；两者本来就在修改清单里，这次是行为增量的记录 |
| 内容 | `addCCArgs` 的 `.ReleaseFast` 从 `-O2` 改为 `-O3`（`.ReleaseSafe` 的交叉引用注释改写为自足表述）；`ClangArgIterator` 的 `.optimize` 分支把所有级别都转发进 `cc_argv`，`-O4` 归一化为 `-O3` |
| 为什么值得改 | 粗粒度 `OptimizeMode` 只有四级，`zig cc -O1/-O2/-O3` 全被折成同一级，连 C 对象缓存键都相同；改后级别既到达 Clang 也进入缓存键 |
| 已知副作用 | `addCCArgs` 的另一个调用方 `src/libs/wasi_libc.zig` 在 wasi 目标下也会拿到 `-O3`；本仓语料不含 wasi 目标 |
| 钉子 | 新门 `work/tools/check-c-opt-flags.sh`（`run-reject.sh` 第 25 道）：参数表 ＋ 模块模式映射 ＋ 两条路端到端跑起来 |
| 上游同步要点 | 上游的 `-O2` 是**有意选择**（注释给了 UB 论证）。合并上游时若它仍写 `-O2`，这是我们的差异而不是上游回归；`check-c-opt-flags.sh` 会先红，按 `docs/zpass-port-checklist.md` 处置 |

**§1 的计数已按 pin 重新测量**：39 个文件，+3,759/−142（见 §1 的读数时点与逐文件对账）。§37 初稿写
的“36 → 37”偏小：`lib/std/zig/parser_test.zig` 的 43 行在 `c5f019c5` 就已落地，`src/Compilation.zig`
随后落地，所以 D162 之后实际是 39 而不是 37 —— 记在这里而不是悄悄改掉，因为“增量靠猜”正是下一次
要对账的原因。
