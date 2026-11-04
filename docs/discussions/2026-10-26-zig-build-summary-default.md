# 让 `zig build` 默认 `--summary all`

日期：2026-10-26。状态：**已实施并钉住**。

- 实现：`lib/compiler/build_runner.zig`（默认值一行 ＋ `printUsage` 五行 ＋ 成功路径注释）
- 钉子：门 `work/tools/gates/check-build-summary-default.sh`（`work/gates.sh` 的 `build-summary` 门）
- 差异账本：`docs/fork-divergence.md` 的“两处 fork 个性化默认值”；上游同步处置见 `docs/port-checklist.md`

本档回答两件仍会被再问的事：默认值现在是什么，以及为什么它落在 build runner 而不是别的层。
实施过程与验证读数归 git。

---

## 1. 现状

`lib/compiler/build_runner.zig` 的 `Run` 初始化：

```zig
// This fork prints the full summary for a plain `zig build`; upstream stays silent unless
// asked. `--watch` keeps the upstream default, because a rebuild loop that printed the whole
// tree every round would bury the changes it exists to show, and `--summary` overrides
// either default.
.summary = summary orelse if (watch) .new else .all,
```

| 调用 | 默认 | 行为 |
|---|---|---|
| `zig build` | `.all` | 成功也打印完整步骤树 |
| `zig build --watch` | `.new` | 省略 cached step |
| `--summary all/new/failures/none` | 覆盖默认 | 顺序解析，后出现者胜出 |

`printUsage` 的五行为：`all` 标 `(default)`、`new` 标 `(default with --watch)`、
`failures` 只写 "Only print failed steps"、`none` 不变。帮助文本与默认值必须同时改：只改默认值会让
`zig build --help` 自相矛盾。

“成功时没有 Build Summary”不是终端截断。零失败时 runner 在成功路径上按 `failures_only` 提前返回：

```zig
// A proper command line application defaults to silently succeeding. This fork's default is the
// full summary instead, so `failures` and `none` are what opt back into that silence.
const failures_only = switch (run.summary) {
    .failures, .none => true,
    else => false,
};
if (failure_count == 0) {
    std.Progress.setStatus(.success);
    if (failures_only) return run.cleanExit();
}
```

`.all` 不命中这条分支，所以零失败也会遍历并打印步骤树。

这是**二进制**的属性，不是 project 的属性：用这个 fork 的 `./zig` 执行 `zig build`，构建任何 project
都得到新默认；用 stock `zig` 则保持上游的静默行为。

build runner 由驱动从 `${zig_lib}/compiler/build_runner.zig` 载入（`src/main.zig` 的 `cmdBuild`，
除 `--build-runner` / `ZIG_BUILD_RUNNER` 外没有别的来源）。`zig_lib` 指向安装目录而不是源码树，所以：

- 只改 `lib/compiler/` 源码、不重建，`./zig build` 仍用旧副本；
- 手改安装副本 `build/stage3/lib/zig/compiler/build_runner.zig` 只在下一次构建前有效，之后被覆盖。

`lib/compiler/` 在源码指纹范围内（`work/tools/lib/source-stamp.sh` 的 `find` 列表包含它），指纹变化让
stage3 重编；bootstrap 链没变，不需要 `--full`。

---

## 2. 为什么放在 build runner，而不是其它层

| 位置 | 能否实现 fork 级默认 | 结论 |
|---|---|---|
| `lib/compiler/build_runner.zig` 的 `Run.summary` | 能，且是唯一直接决定默认值的位置 | **采用** |
| `build.zig` / `build.zig.zon` | 不能：runner 先解析完参数再评估 `build.zig`，`std.Build` 没有 summary API | 不可行 |
| `src/main.zig` 的 `cmdBuild` 注入 `--summary all` | 能，但要在驱动层重新判断用户是否显式传参，并处理 `--`、自定义 runner 等分支 | 逻辑重复，不如 runner 内一行 |
| `--build-runner` / `ZIG_BUILD_RUNNER` 提供一份改过的 runner | 能，但要复制并维护整份 runner | 维护成本过高 |
| 只改安装副本 `build/stage3/lib/zig/compiler/build_runner.zig` | 生效到下一次构建，然后被覆盖 | 不可持续 |
| 改 stock 安装目录 | 只影响 stock，不属于 fork，升级即丢 | 排除 |
| shell 函数 / alias | 只影响一个交互 shell，脚本、IDE、CI 都不生效 | 不满足 fork 级目标 |
| 在 `stage3.args` 里加 `--summary all` | 只影响 `work/build.sh` 构建 stage3 的那一次 | 局部，不是默认 |

注入方案还多一层风险：它要在 `cmdBuild` 里判断用户是否已经传了 `--summary`，并正确跳过 `--` 之后的
build args；build runner 已经拥有完整解析，把默认值放在解析终点是最小、最不会漂移的位置。

---

## 3. 为什么 watch 保留 `.new`

watch 会反复重建，每轮完整树里的 cached 步骤正是它要省略的噪音；这与“普通 `zig build` 成功时太安静”
是不同场景，保留 `.new` 不违背“普通构建默认全量”的目标，也保留了上游对 watch 的判断。

若日后想合并成一个默认值，就是 `.summary = summary orelse .all`，代价是 watch 每轮全量；显式
`--summary new` 仍可用于 watch。

---

## 4. 配套决定

**内部构建日志不静默。** `work/build.sh` 的增量路径与 `cmake --build` 的全量路径跑同一条
`zig2 build`，参数都来自 `build/stage3.args`（首项是源码树的 `--zig-lib-dir`），所以两条路径都会用改过的
runner，stage3 构建日志会比以前长。不追加 `--summary failures` 的理由有三条：只在 `work/build.sh` 里加
会让两条路径的日志形状不同；把 flag 写进 `CMakeLists.txt` 要动一个上游文件的构建配方；步骤树本身是证据
（哪些 step 命中缓存），而构建日志本来就落在 `work/log/build-*.log`。

**行为用门钉住，而不是加一条套件用例。** 默认值回归时其它检查全绿——成功时静默正是上游行为——所以门读
三种调用的行为而不是源码：默认成功必须打出 `Build Summary`，`--summary failures` 与 `--summary none`
必须沉默，`--help` 不得再称 `failures` 是默认。门带 `--zig` 参数用于变异验证：把安装副本里那一行改回
`.failures`，门立刻以 `FAIL: the default 'zig build' printed no summary` 失败（安装副本在构建期读取，
这一步不需要重建）；恢复后即 OK。没亲眼见过失败形状的门还不算门。

---

## 5. 验证

```sh
./work/gates.sh --only build-summary
```

门的 fixture 是 `work/tools/gates/testdata/build-summary/build.zig`，一个空 project，只用来让 runner 有
东西可打印。它不能用仓库根：那里的 `build.zig` 是上游的真构建脚本，会编整个编译器。门用自己的 cache
（`work/cache/gates/build-summary/local`），所以不受编译器构建缓存的影响。

`work/run-unit.sh` 在 `args` 里显式传 `--summary all`，不会因这个默认值变红。

---

## 6. 边界

`--summary` 只控制 runner 结束时的打印，不改变 step 图、缓存、编译命令、退出码或测试结果。成功时的唯一
可观察差异是 stderr 上的摘要树；显式 `--summary failures` / `--summary none` 仍可恢复静默。
