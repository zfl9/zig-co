# 相对上游 0.15.2 的完整 diff review

目的是回答三个问题：**z 方言的设计是否 ok**、**是否 port-friendly**、**是否逻辑自洽**。

基线是上游 `0.15.2`（`e4cbd752 Release 0.15.2`）。fork 的源码树 `work/zig-src` 没有自己的 `.git`，
上游历史留在 `.git-official`（一个裸 git-dir），所以差分是：

```sh
cd work/zig-src
git --git-dir=.git-official --work-tree=. diff 0.15.2 --stat
git --git-dir=.git-official --work-tree=. diff 0.15.2 -U8 -- <file>
```

新文件（`src/z_lower.zig`、`lib/std/ztask.zig`）是未跟踪状态，不在 `diff` 里，用 `wc -l` 计。

## 1. 总账

| 项 | 数 |
|---|---|
| 修改的上游文件 | **36** |
| 新增文件 | **2**（`src/z_lower.zig` 10,443 行、`lib/std/ztask.zig` 135 行） |
| 上游侵入 | **+3,598 / −124** |
| 新增总量 | 10,443 + 135 + 3,598 = **14,176 行** |
| `z_lower` 占比 | **73.7%** |
| 改写强度 | 124 / (3,598 + 124) = **3.3%** |

有删除的文件只有 15 个，删除总计 124 行；其余 21 个文件是**纯加法**。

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

## 10. 后续轮次

| 轮次 | 范围 | 关注 |
|---|---|---|
| 3 | `src/Sema.zig`（22 行删除 + 5 处改写点） | 是否破坏上游语义 |
| 4 | `src/Air.zig` 167 行（z tag 族、`hasZTag`、`isZResidueTag`） | tag 分类是否自洽 |
| 5 | `src/codegen/llvm.zig` 314 行 + 四后端 backstop | 唯一后端是否真够 |
| 6 | `src/z_lower.zig` + `lib/std/ztask.zig`（10,578 行） | 内部自洽（性质与上游 diff 不同） |
