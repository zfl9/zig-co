# 让 `zig build` 默认 `--summary all`：fork 级修改提案

日期：2026-10-26。状态：**已实施**（`lib/compiler/build_runner.zig` ＋ 新门
`work/tools/check-build-summary-default.sh`；落地决定见文末「实施记录」）。

调研对象：本仓 `work/zig-src`（Zig 0.15.2 fork，含 z 方言与其它 fork 个性化修改）。
行号是当前工作树的时点读数，会随源码漂移；实现时以函数名和代码形状为准。

关联锚点：
- `lib/compiler/build_runner.zig`：`--summary` 解析、`Run` 初始化、`printUsage`、`Summary`
- `src/main.zig`：`cmdBuild`（build runner 的编译来源）
- `lib/std/Build.zig`：公开构建 API（没有 summary 设置）
- `work/build.sh`、`work/tools/source-stamp.sh`：fork 的构建入口与源码指纹

---

## 1. 结论先行

**推荐在 fork 的 `lib/compiler/build_runner.zig` 里把非 watch 模式的默认值从 `.failures` 改为 `.all`，
并同步帮助文本与注释。**

```diff
-        .summary = summary orelse if (watch) .new else .failures,
+        .summary = summary orelse if (watch) .new else .all,
```

这是一个 **fork 级默认行为**：凡是使用这个 fork 的 stage3 编译器（`./zig`）执行的 `zig build`，
无论构建的是哪个 project，成功时都会打印完整步骤树；stock `/usr/local/bin/zig` 不受影响。

保留 `--watch` 的 `.new` 默认值：watch 会反复重建，每轮打印完整树噪音过大；这与“普通
`zig build` 成功时太安静”是不同场景。需要 watch 也全量时，显式传 `--summary all` 即可。

选择这个位置而不是 `build.zig`、shell wrapper 或 `src/main.zig` 的原因见 §5；具体改动与验证见 §3、§4。

---

## 2. 现状与源码证据

### 2.1 默认值确实由 build runner 决定

`work/zig-src/lib/compiler/build_runner.zig` 的 `--summary` 分支（约 191-200 行）只负责解析并保存
用户传入的值：

```zig
} else if (mem.eql(u8, arg, "--summary")) {
    const next_arg = nextArg(args, &arg_idx) orelse
        fatalWithHint("expected [all|new|failures|none] after '{s}'", .{arg});
    summary = std.meta.stringToEnum(Summary, next_arg) orelse {
        fatalWithHint("expected [all|new|failures|none] after '{s}', found '{s}'", .{
            arg, next_arg,
        });
    };
}
```

默认值在 `Run` 初始化处（约 424 行）：

```zig
.summary = summary orelse if (watch) .new else .failures,
```

`Summary` 枚举（约 1495 行）：

```zig
const Summary = enum { all, new, failures, none };
```

成功路径在 `failures_only` 为真时直接提前返回（约 728-736 行）：

```zig
// A proper command line application defaults to silently succeeding.
// The user may request verbose mode if they have a different preference.
const failures_only = switch (run.summary) {
    .failures, .none => true,
    else => false,
};
if (failure_count == 0) {
    std.Progress.setStatus(.success);
    if (failures_only) return run.cleanExit();
}
```

所以“成功时没有 Build Summary”不是终端截断，而是 `.failures` 在零失败时走 early return。
改成 `.all` 后该分支不再命中，成功时也会遍历并打印完整步骤树。

当前行为汇总：

| 调用 | 当前默认 | 改成 `.all` 后（非 watch） |
|---|---|---|
| `zig build` | `.failures`，成功时静默 | `.all`，成功时打印完整树 |
| `zig build --watch` | `.new`，省略 cached step | 保持 `.new` |
| `--summary all/new/failures/none` | 覆盖默认值 | 仍然覆盖，后出现者胜出 |

### 2.2 `build.zig` 没有设置入口

检索 `work/zig-src/lib/std/Build.zig`：

```sh
rg -n 'summary' work/zig-src/lib/std/Build.zig
# 0 hit
```

build runner 先解析 `--summary`，再评估 `build.zig`；`build.zig` 无法回写 `Run.summary`。
`build.zig.zon` 是包元数据，也不控制 build runner。唯一的“换 runner”通道是
`--build-runner <file>` / `ZIG_BUILD_RUNNER`（`src/main.zig` 的 `cmdBuild`，约 4890、4973、
5189-5195 行），它要求维护一整份 runner 源码，不适合作为这个默认值的实现位置。

### 2.3 build runner 的安装副本

`src/main.zig` 以 `${zig_lib}/compiler/build_runner.zig` 为根模块编译 runner。`zig_lib` 指向
编译器安装目录，不是源码树。对 fork 来说：

```text
work/zig-src/lib/compiler/build_runner.zig                  ← 源码，唯一应修改的地方
work/zig-src/build/stage3/lib/zig/compiler/build_runner.zig ← ./zig 实际读取的安装副本
```

两份当前内容相同（`cmp` 返回 0）。因此：

- 只改源码、不重新构建/安装，`./zig build` 仍用旧副本，默认不会变；
- 只改安装副本，下一次 `./work/build.sh` 会从源码重新安装，改动会静默丢失；
- 正确流程是改源码，然后执行 `./work/build.sh`。`lib/compiler/` 在源码指纹范围内
  （`work/tools/source-stamp.sh` 的 `find` 列表包含它），所以 stage3 的版本元数据会变化；
  版本串是缓存键的一部分，stage3 会因此重编（不是只复制 lib 的秒级操作），但 bootstrap 链没变，
  **不需要 `--full`**。

### 2.4 这个改动只覆盖 fork

当前机器的解析结果：

```text
$ command -v zig
/usr/local/bin/zig

$ readlink -f /usr/local/bin/zig
/opt/zig-x86_64-linux-0.15.2/zig

$ ./zig version
0.15.2+ztask.dc2f838dff091a5634091b10d94655f79f1a08a8e093514b830db956e263047d
```

| 入口 | 实际编译器 | 本提案是否影响 |
|---|---|---|
| `zig`（裸命令） | `/usr/local/bin/zig` → stock 0.15.2 | **否** |
| `./zig`（仓库根符号链接） | `work/zig-src/build/stage3/bin/zig` | **是** |
| `work/build.sh` 的 `zig2 build` | `work/zig-src/build/zig2` + 源码 `lib/` | **是**，见 §6 |

要让日常裸 `zig build` 也走 fork，需要让 PATH 指向 `./zig`（或使用 `./zig`）；这是使用方式问题，
不是本提案的代码改动。

---

## 3. 推荐修改

### 3.1 修改默认值

`work/zig-src/lib/compiler/build_runner.zig`（`Run` 初始化，约 424 行）：

```diff
-        .summary = summary orelse if (watch) .new else .failures,
+        .summary = summary orelse if (watch) .new else .all,
```

### 3.2 同步帮助文本

同一文件的 `printUsage`（约 1355-1360 行）。当前文本把 `failures` 标成默认，改后必须同步，
否则 `zig build --help` 会自相矛盾：

```diff
         \\  --summary [mode]             Control the printing of the build summary
-        \\    all                        Print the build summary in its entirety
-        \\    new                        Omit cached steps
-        \\    failures                   (Default) Only print failed steps
+        \\    all                        Print the build summary in its entirety (default)
+        \\    new                        Omit cached steps (default with --watch)
+        \\    failures                   Only print failed steps
         \\    none                       Do not print the build summary
```

如果不想在 `all` 与 `new` 两行都加括号说明，也可以在 `--summary [mode]` 下一行加一条总说明；
关键是不能再声称 `failures` 是默认。

### 3.3 同步成功路径注释

约 728 行的注释仍描述“默认静默”，改后要改成事实：

```diff
-    // A proper command line application defaults to silently succeeding.
-    // The user may request verbose mode if they have a different preference.
+    // A proper command line application defaults to silently succeeding. This fork
+    // prints the full summary by default; `failures` and `none` opt back into silence.
```

### 3.4 为什么保留 watch 的 `.new`

watch 模式的输出频率远高于普通构建。`--summary all` 每轮都会列出 cached 步骤；在持续重建中
这正是需要省略的噪音。保留 `.new` 不违背“普通 `zig build` 默认全量”的目标，也保留了上游对
watch 场景的判断。

如果希望“任何 `zig build` 都 all”，可以把该行改成：

```zig
.summary = summary orelse .all,
```

代价是 watch 每轮完整树；建议先用 §4 的验证观察实际输出量，再决定是否合并这两个场景。

### 3.5 实施步骤

```sh
# 1. 修改源码：默认值、帮助文本、成功路径注释
# 2. 走增量入口；不是 --full（stage3 会因版本串变化重编）
./work/build.sh

# 3. 确认源码与安装副本一致
cmp work/zig-src/lib/compiler/build_runner.zig \
    work/zig-src/build/stage3/lib/zig/compiler/build_runner.zig

# 4. 确认安装副本里的默认值
grep -n 'summary = summary orelse' \
    work/zig-src/lib/compiler/build_runner.zig \
    work/zig-src/build/stage3/lib/zig/compiler/build_runner.zig
```

---

## 4. 验证

### 4.1 帮助文本与默认值

```sh
./zig build --help | sed -n '/--summary/,+5p'
```

期望：`all` 标为 default（或总说明写明 default），`failures` 不再标 default。

### 4.2 成功构建的默认输出

仓库根的 `build.zig` 是刻意留的空壳，只负责锚定项目根与缓存目录；用它做最小验证即可：

```sh
./zig build
```

期望：即使成功，也打印类似

```text
Build Summary: 1/1 steps succeeded
install cached
```

改前同样命令应完全无输出。

### 4.3 显式覆盖仍生效

```sh
./zig build --summary failures   # 成功时应静默
./zig build --summary none       # 成功时应静默
```

因为 runner 顺序解析 `--summary`，后者覆盖前者；用户的显式选择不会被默认值吃掉。

### 4.4 回归检查

```sh
./work/run-unit.sh
```

`work/run-unit.sh` 已经在 `args` 里显式传 `--summary all`，所以这条用例不会因默认值变化而变红；
它主要确认 build runner 改动没有影响单测构建、摘要解析和退出码。若只想做最小验证，§4.1-4.3
已足够覆盖本改动；全量单测按仓库对 `work/zig-src/**` 改动的常规纪律决定。

---

## 5. 为什么选 build runner，而不是其它层

| 位置 | 能否实现 fork 级默认 | 结论 |
|---|---|---|
| `lib/compiler/build_runner.zig` 的 `Run.summary` | 能，且是唯一直接决定默认值的位置 | **推荐** |
| `build.zig` / `build.zig.zon` | 不能：runner 已解析完参数，`std.Build` 无相关 API | 不可行 |
| `src/main.zig` 的 `cmdBuild` 注入 `--summary all` | 能，但要在驱动层重新判断用户是否显式传参，并处理 `--`、自定义 runner 等分支 | 逻辑重复，不如 runner 内一行 |
| `--build-runner` / `ZIG_BUILD_RUNNER` 提供一份改过的 runner | 能，但要复制并维护整份 runner | 维护成本过高 |
| 只改 `build/stage3/lib/.../build_runner.zig` | 能生效到下一次构建，但会被覆盖 | 不可持续 |
| 改 `/opt/.../lib/.../build_runner.zig` | 只影响 stock，不属于 fork，升级即丢 | 排除 |
| shell 函数 / alias | 只影响一个交互 shell，脚本、IDE、CI 都不生效 | 不满足 fork 级目标 |
| 在 `stage3.args` 里加 `--summary all` | 只影响 `work/build.sh` 构建 stage3 的那一次 | 局部，不是默认 |

`src/main.zig` 的注入方案还多一层风险：它需要在 `cmdBuild` 里判断用户是否已经传了
`--summary`，并正确处理 `--` 之后的 build args；而 build runner 已经拥有完整的解析逻辑，
把默认值放在解析终点是最小、最不会漂移的位置。

---

## 6. 影响面与配套决定

### 6.1 `work/build.sh` 的日志会变长

`work/build.sh` 的增量路径执行：

```sh
build/zig2 build --prefix build/stage3 "${STAGE3_ARGS[@]}"
```

`stage3.args` 的第一项是源码树的 `--zig-lib-dir`（`work/zig-src/lib`），所以 `zig2` 也会使用
改过的 build runner。结果是：构建 stage3 的内部 `zig2 build` 也会默认打印完整树，构建日志会比
现在长。

这不一定需要处理。如果希望内部构建日志保持现在的简洁，可以在生成 `ZIG_BUILD_ARGS`
（`CMakeLists.txt` 中写入 `stage3.args` 的那一处）时追加一个显式的
`--summary failures`；这样：

- 用户直接执行 `./zig build`：仍然是 fork 的新默认 `all`；
- `work/build.sh` / `cmake --build` 构建编译器：显式选择 `failures`，日志形状不变。

但这是一项单独的取舍：如果构建日志变长反而有助于观察 stage3 的步骤树，就不要加。无论选哪边，
都应在提案落地时明确记录，避免以后把“构建日志为什么不一样”当成回归。

### 6.2 没有现有测试钉住默认值

当前仓库没有针对 build runner 默认 summary 的测试；`work/run-unit.sh` 只显式传
`--summary all`。因此本改动的最小验证是 §4.2/§4.3 的命令。

如果要把行为钉住，最自然的落点是现有的构建配置检查，而不是新增一套矩阵：
在 `work/tools/check-build-config.sh` 之类的脚本里断言 `zig build --help` 的 summary 默认说明，
或在仓库根用一个无副作用的 `zig build` 断言成功时出现 `Build Summary`。这会新增一条对
build runner 输出的依赖，需评估是否值得；本提案不强制要求。

### 6.3 fork 差异记录

如果 `docs/upstream-diff-review.md` 仍是 fork 差异的权威账本，应把
`lib/compiler/build_runner.zig` 加入修改文件清单，更新文件计数与差异说明；上游同步时按
`docs/zpass-port-checklist.md` 的流程检查这一处是否被上游吸收或改写。

这是本提案引入的唯一非 z 语义改动，但它属于 fork 已接受的个性化范围；把它记录在案，比让它成为
一处无主的上游文件差异更重要。

### 6.4 不是构建行为变化

`--summary` 只控制 runner 结束时的打印，不改变 step 图、缓存、编译命令、退出码或测试结果。
成功时的唯一可观察差异是 stderr 上的摘要树；显式 `--summary failures/none` 仍可恢复
原来的静默行为。

---

## 7. 建议落地顺序

1. 改 `build_runner.zig` 的默认值、帮助文本、注释（§3.1-§3.3）。
2. 执行 `./work/build.sh`，确认源码与安装副本一致（§3.5）。
3. 用仓库根空壳构建验证默认输出与显式覆盖（§4.2/§4.3）。
4. 决定 `work/build.sh` 的内部日志是否显式 `--summary failures`（§6.1），并记录理由。
5. 更新 fork 差异账本（§6.3），必要时补一条回归检查（§6.2）。
6. 正常提交；提交信息按仓库规范写成
   `feat(build): make zig build default to the full summary` 之类的祈使句。

如果只做第 1-3 步，这个 fork 的普通 `zig build` 就已经默认 `--summary all`；第 4-6 步是让这次
个性化修改在日志、文档和后续上游同步中保持可解释。

---

## 8. 实施记录（2026-10-26）

**改动**（`lib/compiler/build_runner.zig`，+10/−6）：

1. `Run.summary` 默认值非 watch 分支 `.failures` → `.all`，并在该行上方写明"这是 fork 默认、
   watch 保留上游判断、`--summary` 两者都能覆盖"。
2. `printUsage` 五行：`all` 标 `(default)`、`new` 标 `(default with --watch)`、`failures` 去掉
   `(Default)`。
3. 成功路径注释改写：说明本 fork 的默认是全量摘要，`failures` / `none` 才是"退回沉默"。

**§6.1 的决定：不静默内部构建日志。** 理由是两条路径必须一致：增量路径由 `work/build.sh` 直接跑
`zig2 build`，全量路径由 `cmake --build` 跑同一条命令，参数都来自 `build/stage3.args`；只在
`work/build.sh` 里追加 `--summary failures` 会让两条路径的日志形状不同，而把 flag 放进
`CMakeLists.txt` 又要动一个上游文件的构建配方。另外，stage3 构建的步骤树本身是有用证据
（哪些 step 命中缓存），而构建日志本来就落在 `work/log/build-*.log` 里，终端只读末尾几行。

**§6.2 的决定：把行为钉住。** 新增门 `work/tools/check-build-summary-default.sh`，挂在
`work/run-reject.sh`（现为 **24** 道门）。它读三种调用加帮助文本的**行为**而不是源码：默认成功
必须打出 `Build Summary`；`--summary failures` 与 `--summary none` 必须沉默；`--help` 不得再称
`failures` 是默认。门带 `--zig` 参数用于变异验证：把**安装副本**里那一行改回 `.failures`，门立刻
以 `FAIL: the default 'zig build' printed no summary` 失败；恢复后即 OK（安装副本在构建期读取，
所以这一步不需要重建）。

**§6.3 的决定：账本已记。** `docs/upstream-diff-review.md` 末尾追加了这次 fork 差异的条目
（修改的上游文件 36 → **37**），并注明该档的总量合计仍是上一次的时点读数。

**验证**：`./work/build.sh --incremental` 重建；`cmp` 源码与安装副本一致；`./zig build` 打出
`Build Summary: 1/1 steps succeeded` / `install cached`；两条显式静默分支无输出；四条腿全量在指纹
`70d184dd…` 下逐项与上一水线相同（558／70＋24 闸／70／12＋1、`perf-` 8/8）。
