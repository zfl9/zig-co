# 工作规范（活文档 · 强制纪律）

> 2026-08-28 定稿。违反本规范的直接后果是假回归/文件丢失/矩阵误判——
> 每条都有历史事故背书。持续维护，与 progress.md 同级权威。

## 1. 文件收纳纪律（0.9 定稿：禁用 /tmp）

**禁止使用 /tmp 及项目目录之外的任何位置存放工作文件**（源码探针、
测试用例、取证脚本、日志、二进制产物——一律不许）。

所有文件必须落在项目目录内，按性质归位：

| 位置 | 性质 | 版本控制 |
|---|---|---|
| `tests/` | 转正正例（必须带严格断言：结果不对 `@panic`） | ✅ git |
| `tests-fail/` | 期望编译期拒绝组（优雅拒绝，不得崩溃） | ✅ git |
| `tests-bug/` | 在账 bug 铁证（run-all 不扫描；修复后转正并移除） | ✅ git |
| `tests-probe/` | 探针暂存区（分拣完成即转正/删除，不留存量） | ✅ git |
| `work/tmp/` | 编译/运行临时产物（cache-dir、femit-bin 落点） | ❌ gitignore |
| `work/log/` | 构建/矩阵日志（脚本自治落盘，latest 符号链接） | ❌ gitignore（.gitkeep 保留） |
| `work/run/` | run-all 矩阵产物目录 | ❌ gitignore |
| `work/probe/` | 已废除（V69 收纳后清空；探针一律进 tests-probe/） | — |

- 背书：/tmp 是 tmpfs，与系统共享且重启即失；此前 /tmp/zig-co 下 36 个
  探针文件在会话交接后无法追溯到上下文（2026-08-28 全量人工清点后
  确认 0 遗漏才删除）。work/tmp 写满 tmpfs 曾致矩阵大面积静默假失败。
- 编译用例的 cache-dir 必须用项目内路径：
  `--cache-dir work/tmp/qd/fX --global-cache-dir work/tmp/qd/gX`。
- build-fast.sh / run-all.sh 的 TMPDIR 已统一收敛到 work/tmp。

## 2. 构建与测试：一律走自治脚本（禁止手动重定向）

```bash
./work/build-fast.sh              # 增量构建 stage3（~5m；日志自治）
./work/run-all.sh -j8 [kw...]     # x86_64 矩阵（默认）
./work/run-all.sh --llvm -j8      # LLVM 对照矩阵；双绿才算过
```

- 两脚本均 `exec > >(tee LOG) 2>&1` 自治落盘 work/log/，退出时自动展示
  摘要（`==== 构建成功/失败 ====`）——**不要**再 `| grep`、`> file` 手动
  重定向（会丢错误摘要行；2026-08-27 曾因 tail -1 吞掉构建失败信息，
  用旧二进制白跑一轮取证）。
- 后台运行唯一姿势：`nohup ./work/build-fast.sh > /dev/null 2>&1 &`，
  轮询 `work/log/build-fast-<mode>.pid`。
- 判定语义：tests/ 编译+运行 rc==0 即 PASS（值对错靠文件内断言保证）；
  tests-fail/ 编译拒绝即 PASS；编译器崩溃计 ABORT（0 容忍）。
- **矩阵规模按改动面匹配**：纯注释/单用例改动用 keyword 过滤子集即可
  （如 `./work/run-all.sh -j8 fail-` 只跑 tests-fail 组、`-j8 method-call`
  只跑相关用例）；**全量双矩阵只留给机制改动**（Sema/link 等核心改动
  收口）。LLVM 对照同理，过滤是对称的（`--llvm -j8 fail-`）。
  keyword 是文件名子串匹配，覆盖 tests/ 与 tests-fail/ 两目录。

## 3. 测试用例纪律

- **严格断言强制**：结果不对直接 `@panic`（或 `return error.X`），
  杜绝只 print 不判——run-all 只看 rc，无断言的用例 = 假绿。
- 转正模板见 tests/method-call-snapshot.zig（头部注释写场景语义 +
  取证链，main 内断言期望值）。
- 探针四态分拣：ok+值对→转 tests/；优雅拒→tests-fail/；错值/崩→
  tests-bug/（记根因与路线）；废案→直接删，不留无断言文件。

## 4. 日志与取证纪律

- fn id 每次编译漂移（cache 状态不同 InternPool 编号不同）——跨构建
  对照日志必然得出假结论；日志对照必须同一次构建的输出。
- 编译器二进制陈旧检测：run-all 默认拒绝早于源码 mtime 的编译器
  （ZIG_CO_ALLOW_STALE=1 放行）；**构建输出必须看到「构建成功」行**。
- 取证插桩统一 env 开关（如 Z_CO_QDIAG），收口前 grep 确认 0 残留；
  插桩清理本身要过全量矩阵。

## 5. 提交纪律

- 每轮收口：progress.md 补章节 + tests-bug/README 同步 + 双矩阵全绿
  → commit → push（`git push origin master`）。
- 交接文档命名 `docs/handoff-YYYYMMDD-<段>.md`，收口状态必须写明
  HEAD、矩阵数、在账清单、下一步精确坐标。

## 6. 版本策略（2026-08-31 定案）

**核心目标**：跟随上游 zig 版本，保持与现有 zig 代码库/项目兼容；
本 fork 是「最小侵入性增加 z 语义扩展」。

**版本格式**（semver build metadata，`+` 后不参与优先级比较）：

```
release：0.15.2+ztask
  dev：  0.15.2+ztask.<commit_hash>
```

- **patch 跟随上游**（不改上游版本号）：程序检查 `patch == 2`、
  `zig_version.order(上游) == .eq` 等均可通过——兼容性最优。
- **+ztask 标识 fork**：ztask = ~/ztask 项目理念的 zig 移植（z_ 前缀
  命名亦源于此）。官方 dev 用 `-dev.N+hash`（pre-release，排序低于
  上游，可能被版本检查误拒）；我们用 `+ztask.<hash>`（build metadata，
  与上游排序相等）——避免 pre-release 语义差异，兼容性更好。
- **缓存隔离**（V64 教训，progress.md §V64）：cache manifest 以版本串
  为键，+ztask 后缀与上游/自家旧版区分，防撞键复用旧缓存条目。

**实施位置**（两处同步，勿再硬编码进脚本）：

| 路径 | 位置 | 说明 |
|---|---|---|
| 全链（cmake） | `work/zig-src/CMakeLists.txt` ZIG_VERSION_* 块 | `RESOLVED_ZIG_VERSION` 初始 `+ztask`；describe 失败用 `git rev-parse --short=9` 追加 hash；CMake `VERSION_EQUAL/GREATER` 不识别 `+` 后缀，比较前剥除 |
| 增量（zig build） | `work/zig-src/build.zig` version 逻辑 | `version_string` 初始 `+ztask`；describe 失败 rev-parse 追加；dev 分支产出 `+ztask.<hash>` |
| 覆盖（特殊） | `-DZIG_VERSION`（cmake）/ `-Dversion-string`（zig build） | 构建时完全覆盖版本串 |

**禁止**：把版本串硬编码进 work/build.sh / work/build-fast.sh（0.15.3
历史遗留已清除，2026-08-31）。
