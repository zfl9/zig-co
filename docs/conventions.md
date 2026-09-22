# 工作规范（活文档 · 强制纪律）

> 2026-08-31 修订（V86 瘦身 + sessions 收纳后）。违反本规范的直接后果是假回归/文件丢失/矩阵误判——
> 每条都有历史事故背书。持续维护，与 progress.md 同级权威。

## 1. 文件收纳纪律（0.9 定稿：禁用 /tmp）

**禁止使用 /tmp 及项目目录之外的任何位置存放工作文件**（源码探针、
测试用例、取证脚本、日志、二进制产物——一律不许）。

所有文件必须落在项目目录内，按性质归位：

| 位置 | 性质 | 版本控制 |
|---|---|---|
| `tests/` | 转正正例（必须带严格断言：结果不对 `@panic`） | ✅ git |
| `tests-reject/` | 期望编译期拒绝组（优雅拒绝，不得崩溃） | ✅ git |
| `tests-bug/` | 在账 bug 铁证（run-tests 不扫描；修复后转正并移除） | ✅ git |
| `tests-probe/` | 探针暂存区（分拣完成即转正/删除，不留存量） | ✅ git |
| `work/tmp/` | 人工/agent 实验临时区（脚本**不碰**） | ❌ gitignore |
| `work/tmp/transient/` | 脚本自有临时区（`TMPDIR` 落点；超 2h 自动删） | ❌ gitignore |
| `work/log/` | 构建日志与矩阵运行目录（脚本自治落盘 + **自治裁剪**；`build.log` 与 `run-<suite>` 符号链接指向最新） | ❌ gitignore（.gitkeep 保留） |
| `work/log/run-<suite>-<stamp>/` | 单次矩阵产物：`matrix.log`（原控制台全文）+ 每 case 证据 | ❌ gitignore |

- 背书：/tmp 是 tmpfs，与系统共享且重启即失；此前 /tmp/zig-co 下 36 个
  探针文件在会话交接后无法追溯到上下文（2026-08-28 全量人工清点后
  确认 0 遗漏才删除）。work/tmp 写满 tmpfs 曾致矩阵大面积静默假失败。
- 编译用例的 cache-dir 必须用项目内路径：
  `--global-cache-dir work/tmp/gc-xxx --cache-dir work/tmp/cache-xxx`，femit-bin 同理 `work/tmp/...`。
- `work/build.sh` / `run-*.sh` 的 TMPDIR 已统一收敛到 **`work/tmp/transient/`**，且 2h TTL 只作用于
  该子目录——**`work/tmp/` 根留给人工/agent**，脚本不读取也不清理（早先 TTL 扫全树，会静默删掉
  人工文件；两角色挤在一处的缺陷已修）。
- **矩阵产物与 transcript 同目录**（2026-09-11 合并）：原先 transcript 落 `work/log/run-<suite>-<stamp>.log`
  （永久）、每 case 证据落 `work/run/<suite>/z<suite>_<pid>/`（每 suite 留 3），两者保留策略相反，
  导致 445 份 transcript 指向已被删掉的证据目录。现改为**一次运行一个目录**
  `work/log/run-<suite>-<stamp>/`（含 `matrix.log` 与证据），同生共死、一起裁剪。
- **每 suite 串行**（2026-09-11）：同一 suite 同时只允许一个矩阵在跑。`run.sh` 启动时若
  `work/log/run-<suite>.pid` 指向**存活**进程则直接报错退出（rc=2），否则接管并覆盖。
  目录名里不再带 pid（那是并发隔离的产物）：串行化后时间戳已足够，且与 `build-<stamp>.log`
  同形。**串行的理由**：并发时裁剪会删掉另一个 run 正在写的目录（其 per-case 文件与判词
  收集随之消失，历史事故：「once lost 5 cases' verdict lines」），且二者会互写同一个 latest
  链接。不同的 suite 仍可并行。
- **work/log 自治裁剪**（2026-09-11）：每个脚本负责清理**自己写的**日志，各自只留最新
  `ZIG_CO_LOG_KEEP` 份（默认 1）——`build.sh` 管 `build-<stamp>.log`，`run.sh` 管
  `run-<suite>-<stamp>/` 目录。**按计数裁剪而非按龄**（按龄会让连续运行永远“新鲜”，
  曾实测 67 目录 61G）；当前正在写的那份显式排除，不依赖“它看起来最新”（防时钟回拨）；
  `run.sh` 只匹配目录，所以 `build.log` / `run-<suite>` 符号链接永不会被当作裁剪目标。
  遗留扁平日志（`build-fast-llvm-*`、`run-all-*` 等旧工具产物）不属于任何在用脚本，不会被碰。

## 2. 构建与测试：一律走自治脚本（禁止手动重定向）

```bash
./work/build.sh                   # 构建 stage3；自动判定全量/增量（~2-5m 增量，日志自治）
./work/build.sh --full            # 强制 cmake 全量（bootstrap 链变更时）
./work/run-tests.sh [kw...]       # tests/ 全量矩阵（恒走 LLVM；并发默认 -j16）
./work/run-reject.sh [kw...]      # tests-reject/ 期望拒绝组（reverse 模式）
./work/run-tests.sh anytype       # 关键字过滤（basename 子串匹配）
```

- 四个 suite 脚本（`run-tests` / `run-reject` / `run-probe` / `run-bug`）均为
  `work/run.sh` 引擎的薄壳（各自只声明 `ZIG_CO_SUITE_DIR`＋`ZIG_CO_SUITE_MODE`）；
  统一 CLI（`[-jN] [keyword...]`）、统一 verdict 词表与 summary 格式。
  **不要手传 `-j16`**：`-j16` 就是默认值，显式传参只是噪声；`-jN` 只在确需改变并发度时使用。
- 脚本均 `exec > >(tee LOG) 2>&1` 自治落盘 `work/log/`（`build-<stamp>.log` /
  `run-<suite>-<stamp>/`，各自的符号链接分别是 `build.log` / `run-<suite>`），退出时自动展示摘要——**不要**再 `| grep`、`> file` 手动
  重定向（会丢错误摘要行；2026-08-27 曾因 tail -1 吞掉构建失败信息，
  用旧二进制白跑一轮取证）。
- **一次 bash 调用只做一种任务**（2026-09-13 用户点名，此前已多次重申）：`build` / `run-*` /
  `ast-check` / `git` / 文件操作**不得串联或并联**在同一条命令里。两层理由：① 各类动作判定口径
  不同（构建看 rc + `BUILD OK`，矩阵看六词 verdict，检查看自身输出），混在一起无法逐项判读；
  ② **管道会吃掉退出码**——`./work/build.sh 2>&1 | tail -n2` 的 rc 是 `tail` 的（恒 0），
  `&&` 守卫**静默失效**，构建失败也会继续往下跑（2026-09-13 实例：把失败的构建当成功读了半轮日志）。
  ⚠️ **违反实例（2026-09-19 凌晨，家里机器 ✓）**：`git push … | tail -2` 后面直接接 `grep`/`sed` ✗ ——
  两类动作同屏 ✓，且推送的 rc 被 `tail` 吃掉 ✗。自警 ✓：`git` 与查询/文件操作**分开调用** ✓；
  `| tail` 只能在**已看过脚本自身摘要**后用于收窄输出 ✓，不得当唯一判据 ✗。
- **判成败只认脚本自身的摘要**（`BUILD OK` / `==== <suite> summary ====` 的六词 verdict）；要看历史
  就去 `work/log/`（脚本已自治落盘），**禁止**把输出管进 `tail/grep/head` 取“最后几行”当结论。
- 后台运行唯一姿势：`nohup ./work/build.sh > /dev/null 2>&1 &`，
  轮询 `work/log/build.pid`（单入口单 pid，模式写在日志首行）。
- 判定语义（统一六词，绿集随 MODE 变化）：`PASS` 编译+运行成功；`REJECT` 编译期优雅拒绝；
  `COMPILED` reverse 模式下不该编过却编过；`RUNFAIL` 运行失败/运行超时/无 verdict；
  `TIMEOUT` 编译超时；`CRASH` 编译器崩溃（128+signal，含 OOM killer 的 SIGKILL；0 容忍）。
  forward（tests/probe/bug）绿=PASS；reverse（tests-reject）绿=REJECT
  （正/反向下的红词互为镜像）。收尾有会计不变量：各桶之和 == total 且 `other==0`，
  否则报 `HARNESS-ACCOUNTING-ERROR` 并 exit 1。
- **矩阵规模按改动面匹配**：纯注释/单用例改动用 keyword 过滤子集即可
  （如 `./work/run-reject.sh` 只跑 tests-reject 组）；**全量矩阵只留给机制改动**（Sema/PerThread 等核心改动收口）。
  * **补严（2026-09-18 ✓）**：**新增/修改用例文件同样算“单用例改动”** ✓ ⇒ 跑该用例的 keyword 子集即可 ✓
    （`./work/run-tests.sh <kw>` ✓）。**全量的唯一正当理由 = 编译器源码（`work/zig-src/**`）改动收口 / 里程碑** ✓；
    **“想拿一个新的总数报数” ✗ 不是理由** ✓ —— 报数口径 = **上一轮全量 + 本轮 keyword 子集** ✓。
    ⚠️ **违反实例（2026-09-18 夜，家里机器 ✓）**：只新增 1 个用例 + 改 1 处用例注释 ⇒ 却跑了全量
    `./work/run-tests.sh`（8 分钟）✗ ⇒ 记为自警 ✓。
- **模式频率（2026-09-15 定稿；2026-09-18 用户重申 ✓）**：日常验证**只跑 Debug**（上面四个 `run-*.sh` 的默认模式）；
  `-OReleaseFast`（`ZIG_CO_ZFLAGS=-OReleaseFast ./work/run-tests.sh`）**只在里程碑跑**——
  并入主干、大切片落地、最终评估前。每次改动都双模式太慢，收益集中在机制收口处。
  * **重申（2026-09-18 ✓，用户拍定）**：**动 AIR 合成 / 对齐 / ABI / 版式也不再逐次双模式** ✓ ——
    它们同样走“日常 Debug ⇒ 里程碑补 ReleaseFast” ✓，可以攒到里程碑一起跑 ✓（快迭代优先 ✓）。
  * **唯一例外 ✓**：改动若触及**已知“只有 ReleaseFast 才现形”的危险类**（悬垂指针 / 生命周期 /
    未定义行为 ✓，历史实例：`flatCfgLowerTries` 陈旧 AIR 视图 ✓），仍建议**随改动落地就补一次 ReleaseFast** ✓
    —— 这类问题 Debug 恒看不见 ✗，攒到里程碑只会把定位成本推高 ✗。
  * **报数口径 ✓**：报水线时必须**写明跑了哪个模式**（Debug ✓ / Debug+ReleaseFast ✓）；未跑的模式**不隐含通过** ✗。
  * **补严（2026-09-22 ✓）**：**`-OReleaseSmall` 首次全量覆盖** ✓ ⇒ 当场暴露**两个预存缺陷** ✗ ——
    5 例编译器 panic（`TaskHead.resolve` 对**字段未解析**的 `state` union 取 tag ✗，断言在 `Type.unionTagType` ✓）、
    3 例**假阳性** decline（引用扫描越过活跃 `Air.Inst.Data` 成员 ✗，读到复用指令数组里的残字节 ✗ ⇒
    残字节恰好解成指令引用 ✗）✓；两者均已根治（先解析该 union ✓；扫描窗口**按 tag 的活跃成员定界** ✓
    + 第十道锁步门 `work/tools/check-air-data-lockstep.py` ✓）⇒ 三档 **501/501** ✓、census **零漂移** ✓。
  * **已裁定（2026-09-22 ✓）**：`-OReleaseSmall` 与 `-OReleaseFast` **同列为里程碑档** ✓ —— 两者都在
    并入主干 / 大切片落地 / 最终评估前跑 ✓；日常仍只跑 Debug ✓。理由 = 本轮它当场证明价值 ✓：
    “Debug 恒看不见、只在该档现形”的一类问题（类型解析延迟 ✗ / `Air.Inst.Data` 读写面 ✗）它一眼现形 ✓。
- 历史：V86 前双矩阵（`--llvm`/`--x86_64`，`work/probe/`）已废除，C 后端仅 bootstrap 用，`work/ztest.sh` 已删（见 `docs/patches/` 与 `docs/discussions/2026-08-31-backend-slim-v86.md`）。

## 1.7 编译源码内单测（2026-09-19 建立）

* 入口 ✓：**`./work/run-unit.sh [filter]`** ✓ —— 跑到的是 `work/zig-src/src/**` 里的 `test` 块 ✓
  （构建系统已有上游步 `test-unit` ✓，`build.zig:603` ✓；只跑关心的用例用 `-Dtest-filter=<子串>` ✓）。
* **何时必跑 ✓**：凡改动 `work/zig-src/**` ✓ —— 与“全量语料的唯一正当理由”同策 ✓（成本：过滤 ≈47 s ✓ / 全量 ≈87 s ✓）；
  **不进 `run-reject.sh` 关闸** ✗（单测只在源码改动时才有意义 ✓，避免拉长关闸 ✓）。
* **单测的定位 ✓（与语料互补，不是替代 ✓）**：语料只能回答“**运行结果对不对**” ✗ —— 它看不见“**layering 决定对不对**” ✗
  （已发生：值容器槽漏看投递写者 ⇒ 错判栈档 ✓，用例**照旧绿** ✓ = 静默 UB ✓）；单测拿来钉：**纯逻辑 + 边界形状**（空组 ✓ / rank 不回退 ✓ /
  “哪些指令算写者” ✓）。反之，AIR 遍历 / 发射 / 运行期语义 ✗ 仍归语料管 ✓。
* 详见 `docs/sessions/2026-09-19-unit-test-assessment.md` ✓（含可测面分级与“为何 Sema 依赖面不可行” ✓）。

## 2.5 脚本复用纪律（2026-09-05 定稿：禁止重复造轮子）

**禁止自造新 run 脚本/矩阵脚本**；禁止手动拼 `./zig build-exe ...` 跑探针。
现有设施已覆盖 99% 场景，重复造轮子 = 维护负担 + 判定口径漂移：

| 需求 | 唯一正确工具 |
|---|---|
| 构建编译器 | `./work/build.sh`（自动全量/增量；日志自治落盘） |
| tests/ 全量矩阵 | `./work/run-tests.sh [kw...]`（默认 -j16） |
| tests-reject/ 期望拒绝矩阵 | `./work/run-reject.sh [kw...]`（默认 -j16） |
| 守卫覆盖清点（“有守卫无钉子”） | `./work/tools/check-guard-coverage.sh [-v]`（守卫文案 vs `tests-reject/` 注解；白名单 `work/tools/guard-coverage-allowlist.txt`；已接入 `run-reject.sh`，随矩阵自动跑） |
| 拒绝注解与实际首错对账（`// error:` 漂移检测） | `./work/tools/check-reject-annotations.sh [-v] [logdir]`（run-reject.sh **自动附带调用**，无需手动；默认只输出一行 `annotation check: OK/FAIL ...`，成功时仅失败例与末尾一行可见，`-v` 才逐例展开；MISMATCH/NOANN 时退出码 1） |
| tests-probe/ 探针矩阵（PASS/REJECT/COMPILED/RUNFAIL/TIMEOUT/CRASH 六态） | `./work/run-probe.sh [kw...]`（默认 -j16） |
| tests-bug/ 在账 bug 矩阵 | `./work/run-bug.sh [kw...]`（默认 -j16） |
| 标识符批量重命名（大规模改名） | `./work/tools/rename-identifiers.py --file F --map old=new[,old=new...]`（词边界＋双向字节等价证明＋原子写；**禁止** `sed -i`／随手脚本替换） |
| 文件收纳 | 按 §1 表：tests*/ 与 work/tmp、work/log 各司其职 |

- 探针/用例一律进 `tests-probe/`（git 跟踪），禁止放 `work/tmp/` 后手拼
  命令行循环（2026-09-05 平铺教训：`work/triage-zpass.sh` 写死目录+串行
  for 循环被废，统一 run-probe.sh 并行矩阵，基线 29 用例零口径变化）。
- 四个 run 脚本默认并行**恒为 16**（`ZIG_CO_JOBS` 可覆写），统一由 `work/run.sh` 引擎承载，改动需过目引擎与全部薄壳。
  （引擎与薄壳的依赖是单向的：薄壳可在引擎跑完后追加自己的后置检查，如 `run-reject.sh` 附带注解对账；引擎不反向依赖任何薄壳。）
- **例外（唯一允许手调 `./zig` 的场景）**：源码级诊断与单步取证——
  `./zig ast-check <file>`、`./zig build-exe -fllvm --verbose-air <file>`、
  `--debug-log <scope>`（如 `z_lower`）、`--verbose-llvm-ir` 等，产物落
  `work/tmp|work/log`。
- 背书：手动重定向丢错误摘要（2026-08-27）；写死目录脚本无法移植；
  手拼命令行缺缓存隔离/陈旧检测/超时控制/自治日志，判定不可信。

## 3. 测试用例纪律

- **严格断言强制**：结果不对直接 `@panic`（或 `return error.X`），
  杜绝只 print 不判——run-all 只看 rc，无断言的用例 = 假绿。
- 转正模板见 `tests/zfn-generic-anytype-cross.zig`（头部注释写场景语义 +
  去重/帧槽/reload 覆盖点，main 内断言期望值）。
- 探针五态分拣：ok+值对→转 tests/；优雅拒→tests-reject/；错值/崩→
  tests-bug/（记根因与路线）；废案→直接删，不留无断言文件。
- **用例文件名必须自解释（2026-09-13 用户定）**：`rej-*` 的名字以**实际首错的主题**打头，变体形状在后
  （`rej-<area>-<subject>-<variant>.zig`）——不打开文件也要能判断“rej 的是什么”。反例（已改）：
  `rej-zfn-errunion-anytype-cross` / `rej-zfn-fs-write` 的实际首错是 “z_fn with inferred error set”，
  而 `errunion` / `fs-write` 只是变体却占了主题位 ⇒ 现名 `rej-zfn-inferred-errset-anytype-cross.zig` /
  `rej-zfn-inferred-errset-comptime-type-cross.zig` / `rej-zfn-inferred-errset-fs-write.zig`。改名时
  同步更新两处 README 与账本引用，并跑一遍 `run-reject.sh`（注解对账要仍 mismatch=0）。
  **术语**：`area` 用被禁面的原语名——`call` = 普通调用语法/修饰符面（`rej-call-zfn-*`），
  `zcall`/`zfn`/`spawn` = 对应 z 原语面（`rej-zcall-arg-*`）；`variant` 写清触发形状（如
  `hidden-args-auto` = `@call(.auto, …)` 里手写隐藏参数）。历史上的 progress.md 与按日期命名的
  session 文档是记录，不追改；活账本（README / zpass-open-issues）必须同步。
- **`tests-bug/` 不改名（2026-09-13 用户定）**：该目录的语义是“当前实现有 bug，待修”，文件名在三
  分组审计（G1/G3/…）阶段沿用症状命名即可；**先 bugfix，修好实现后才能定性**，再分拣到 `tests/`
  （转正，按覆盖点命名）或 `tests-reject/`（按上面的主题优先规则命名）。提前改成“最终名”会在诊断
  结论变化时反复返工，且会掩盖“尚未定性”这个事实。

## 4. 日志与取证纪律

- fn id 每次编译漂移（cache 状态不同 InternPool 编号不同）——跨构建
  对照日志必然得出假结论；日志对照必须同一次构建的输出。
- 编译器二进制陈旧检测：**按内容指纹，不按 mtime**（2026-09-11 改）。`work/build.sh` 构建成功时
  把源码树（`src/` + `lib/std/` + `build.zig`）的 sha256 写入 `work/zig-src/build/stage3/.source-stamp`，
  `work/run.sh` 在跑矩阵前重算并比对，不一致则拒绝（`ZIG_CO_ALLOW_STALE=1` 放行）。
  判定逻辑集中在 `work/tools/source-stamp.sh`（两脚本 source 同一份，防止范围走偏而静默失效）。
  改 mtime 的原因：`git pull` 与切分支会刷新文件时间而**内容未变**，导致每次 pull 后误报；
  且旧范围只含 `lib/std/zig`，漏掉 `lib/std/ztask.zig` 等顶层文件。
  **构建输出必须看到「构建成功」行**；失败构建不会写新戳，旧戳继续描述磁盘上那个旧二进制（语义正确）。
- 取证插桩统一 env 开关（如 `ZFN_DEBUG_ANYTYPE`），仅 env 开启时打印，收口前 grep 确认 0 残留；
  插桩清理本身要过全量矩阵。

## 5. 提交纪律

- 每轮收口：progress.md 补章节 + tests-bug/README 同步 + **全量矩阵全绿**
  → commit → push（`git push origin master`）。
- **`git commit --only` 与重命名**：`--only` 只提交被点名路径的差异。`git mv A B` 在索引里是
  "新增 B ＋ 删除 A"，只点名 B 会形成"新增 B、A 仍在"的半吊子提交（删除留在暂存区）——
  重命名提交必须**同时点名新旧两个路径**。
- 交接文档收纳 `docs/sessions/YYYY-MM-DD-*.md`（按日归档，见 `docs/README.md`），收口状态必须写明
  HEAD、矩阵数（`pass=N fail=0`）、在账清单、下一步精确坐标。

## 6. 版本策略（2026-08-31 定案）

**核心目标**：跟随上游 zig 版本，保持与现有 zig 代码库/项目兼容；
本 fork 是「最小侵入性增加 z 语义扩展」。

**版本格式**（semver build metadata，`+` 后不参与优先级比较）：

```
release：0.15.2+ztask
  zig2（bootstrap）：0.15.2+ztask.<commit_hash>
  stage3（测试对象）：0.15.2+ztask.<source_fingerprint>
```

- **patch 跟随上游**（不改上游版本号）：程序检查 `patch == 2`、
  `zig_version.order(上游) == .eq` 等均可通过——兼容性最优。
- **+ztask 标识 fork**：ztask = ~/ztask 项目理念的 zig 移植（z_ 前缀
  命名亦源于此）。官方 dev 用 `-dev.N+hash`（pre-release，排序低于
  上游，可能被版本检查误拒）；我们用 `+ztask.<metadata>`（build metadata，
  与上游排序相等）——避免 pre-release 语义差异，兼容性更好。
- **metadata 随产物性质不同**（2026-09-11）：`+` 后是 build metadata，
  但**参与缓存键**（`Compilation.zig`、`Zcu/PerThread.zig`），所以它必须跟随
  **该二进制自身的内容**而非仓库历史：zig2 只在 `--full` 时改变 → 用 commit
  hash；stage3 每次编辑 `work/zig-src` 即改变 → 用源码指纹。两者原先共用
  commit hash，于是**只提交一个文档也会全量重编 4 分钟**（commit 是仓库元数据，
  不是编译器内容）。指纹即 `work/tools/source-stamp.sh` 的 `zig_co_source_fingerprint`，
  与陈旧检查同源——二进制身份与 `run.sh` 比对的值因此不可能分歧。
- **缓存隔离**（V64 教训，progress.md §V64）：cache manifest 以版本串
  为键，+ztask 后缀与上游/自家旧版区分，防撞键复用旧缓存条目。
- **缓存位置**（2026-09-11 收口）：全部落在项目内，无任何系统路径，且**按消费者分离**——
  构建（zig2）用 `work/zig-src/.zig-cache` + `work/zig-src/.zig-global-cache`，测试（stage3）
  用项目根 `.zig-cache` + `.zig-global-cache`。分离的依据是**失效触发条件不同**：构建缓存在
  **zig2** 变化时失效，测试缓存在 **stage3** 变化时失效，而两个脚本都会**整目录删除**，
  共用目录会让一方清掉另一方。原先把全局缓存放在同一目录是错的：`run.sh` 一检测到 stage3
  变化就会连带清掉 build 的全局条目。build 的本地缓存就是默认 fallback
  （`build_root/.zig-cache` = `work/zig-src/.zig-cache`，本就在源码树内，无需覆盖），
  只有全局缓存需显式 `ZIG_GLOBAL_CACHE_DIR` 定向（否则默认在 `~/.cache/zig`）。
  清理一律**整删**（不按条目/快照数），
  因为 `o/` 名是内容哈希、与 `z/` 无静态映射，删单个会留悬空引用；`bash` 侧超预算即整删，
  **两个旋钮按目录类别而非消费者命名**（全局已是一个名字管多个同类目录，本地同理，
  无区分必要）：本地 `ZIG_CO_CACHE_BUDGET_M`（4096）、全局 `ZIG_CO_GLOBAL_CACHE_BUDGET_M`
  （8192，因整删会丢共享 std 产物而定额更宽）；`ZIG_CO_CACHE_KEEP=1` 为逃生口。
- **版本戳外置**（2026-09-11）：`run.sh` 的编译器指纹存 `work/log/.test-cache-stamp`，
  不放在缓存目录内——整删缓存会连戳一起删，下次运行便凭空触发一次无谓的双缓存全清。

**实施位置**（拼装只在 `build.zig` 一处，harness 只提供 metadata）：

| 产物 | 位置 | 说明 |
|---|---|---|
| zig2（bootstrap） | `work/zig-src/CMakeLists.txt` ZIG_VERSION_* 块 | `RESOLVED_ZIG_VERSION` 初始 `+ztask`；describe 失败用 `git rev-parse --short=9` 追加 hash；CMake `VERSION_EQUAL/GREATER` 不识别 `+` 后缀，比较前剥除 |
| stage3（默认） | `work/build.sh` → `-DZIG_STAGE3_VERSION_METADATA`（cmake）/ `-Dversion-metadata`（zig2 直调） | 值 = `zig_co_source_fingerprint`；cmake 侧只挂 stage3 target，**不进** `stage3.args`（configure 期冻结值在增量路径必然陈旧） |
| stage3（无 harness，如手跑 `zig build`） | `work/zig-src/build.zig` version 逻辑 | 未提供 metadata 时维持上游行为：describe 失败 rev-parse 追加 hash |
| 覆盖（特殊） | `-DZIG_VERSION`（cmake）/ `-Dversion-string`（zig build） | 构建时完全覆盖整个版本串 |

**禁止**：把版本串硬编码进 work/build.sh（0.15.3 历史遗留已清除，2026-08-31）；
也禁止从 `build.zig` 反向解析版本串（sed/grep 皆然）——那会造出第二个构造点，
正是本节想消除的分歧源。

## 7. 代码纪律（2026-09-04 定案：高内聚·低耦合·最小侵入）

> 背书：`15a2fd51→8b1d18c6 36 files 1522+` 实证（`Sema 526` 为 `12×` 收敛，`master 6324`），`port` 已纯机械。
> 违反=后续 `port` 成本倍增、合并冲突面扩大。本节与 `docs/sessions/2026-09-04-z-semantics-spec.md §8` 同源。

**目标**：`z` 语义对上游 `zig 0.15.2` 最小侵入；`99%` 变体逻辑收敛 `src/z_lower.zig` 单 `pass`，各层仅留标记/门禁，方便 `git diff --stat` 一键重放 `port` 到新版上游。

**命名**：
- 新增标识一律 `z_`/`Z` 前缀：`z_fn`/`z_call`/`z_yield`/`z_spawn`/`z_resume`/`z_cancel`/`z_task`/`z_label`/`z_br`/`z_condbr`/`is_z_fn`/`isZFn`/`ZSpawn`/`ZLabel`/`ZBr`/`ZCondBr`/`ZTask`/`ActorRet`/`ztask`/`z_lower`；
- 常量跨文件单源：`z_hidden_param_count = 3` 定义在生产者 `AstGen.zig`（`pub`），`Sema.zig`/`z_lower.zig`/`codegen/llvm.zig` 从 `std.zig.AstGen` 读取，同名字面量不得复写（曾靠注释人肉同步，已改为编译期不可能漂移）；
- `Type.isZFn`/`FuncType.is_z_fn` 唯一判别位，不另建旁表。

**注释**：
- 每处新增首行 `// z-pass：` 或 `/// z-pass：` 段注，写清职责/时序/守卫原因（如 `AstGen hidden 3`、`Sema arity-3`、`comptime` 禁、`FuncType R→ActorRet`、`LLVM 原型收窄`），无注释的新分支视为未完成；
- `Sema 526`（`446` 连续 `z_*` 块 + `~80` 钩子）为标记层必须下限——`Task` 合成/`R→ActorRet` 边表/`7×zirZ*` 复用 `analyzeCall` 推导，`port` 时整块 `cp` 即可；
- `AIR` 新 `tag` 即 `z_lower` 输入契约，`Liveness/Verify/print/types` 仅防御透传，`LLVM` 仅 `4` 处 `if(is_z_fn)` 守卫 + `z_label`/`z_br`/`z_condbr` lowering（入口派发 = 标准 `switch_br`）。

**分层**：
- `tokenizer/Parse/Ast` 仅注关键字/节点；`Zir` `Tag u8→u16`（`251→257`，上游自拓后可回退）+ `6` 独立 `tag`；`InternPool/Type` 仅 `is_z_fn` 位；`Zcu/PerThread` 仅 `z_lower_fns/z_fn_user_ret_types` 3 表 + `analyzeFnBodyInner` 尾 `zLowerFnBody` 单钩子；
- `z_lower` 为唯一 `pass` 闭环（`frame pc/params/locals/children` + `spill` + `dispatch` + `spawn/resume/cancel driver`），`Sema` 不展开控制流；
- `dev/llvm_only` 瘦身与 `Config` 强制 `LLVM` 属正交基建，不计 `z` 语义侵入。

**可移植性**：`git diff 4f9203a4 HEAD -- work/zig-src` 的 `36` 文件清单即 `port` 清单；`grep -rn "z-pass\|z_\|isZFn" work/zig-src` 可一键抽补丁；后续 `L1a/L1b/L2` 只增 `z_lower`，`Sema` 不再膨胀。

**瘦身铁律（2026-09-08 定案：编译期剔除，禁止删上游文件）**：差集行数即 port 成本——
删上游文件制造 git diff 噪音，上游更新 rebase 冲突爆炸，与 port-friendly 背道而驰。
一律照抄后端瘦身做法：`dev.Env` 加环境分支 + `Feature` 开关 + 分发点 `dev.check`
（编译期 `void else noreturn` 失活）+ `Config` 静默强制 + CLI 忽略对应 `-fno-*`。
链接器瘦身即按此执行（`llvm_only` 加 6 行 linker 开关，`use_lld` 强制 5 行，
main 忽略 `-fno-lld` 4 行，总计 ~15 行、0 删除；MachO 按 review §12.6 保留）。
瘦身终态（2026-09-09 定案）：codegen 仅 LLVM，link 仅 LLD＋MachO；交叉编译与平台支持
零损失（xcoff/goff 系空桩、spirv/-ofmt=c 系 backend 阶段 pre-existing 出局，见 review §12.9）。

### 7.1 `air_extra` 借用纪律（2026-09-11 定案：reserve-then-borrow）

**背景**：`Sema.air_extra` 是 lowering 既**读**又**增**的单条数组，而 Zig 无借用检查。
**在增长之前取下的切片，增长之后即指向已释放内存**——即 use-after-free。
Debug 下释放块被填 `0xAA`，往往变成越界 panic（幸运）；Release 下无填充无检查，
body 里会静默留下任意残值，**miscompile 且难查**。

**这不是「每处小心」能解决的**：`z_lower.zig` 有 117 处直接取 `air_extra.items` 切片、
80 处 `bodyOf`、77 处 `airViewOf`，而可增长的调用点有 337 处，组合面无法人工穷举。
唯一可靠做法是让**正确写法成为最省事的写法**。

**规范性写法**：`z_lower.zig`（以及任何新增的 `air_extra` 写入方）一律
**先算容量 → 一次性预留 → 再借用 → 全程 `Assume*`**：

```zig
// 1. 先用「值」把容量算出来（长度读出来即成值，无需借用）
const old_then_len: usize = cond_extra.data.then_body_len;
const new_then_len: usize = if (in_then) replacement.len else old_then_len;
const new_else_len: usize = if (in_then) old_else_len else replacement.len;
// 2. 一次性预留：header + 全部尾随项。此后不可能再增长，悬垂窗口为 0。
try sema.air_extra.ensureUnusedCapacity(gpa,
    @typeInfo(Air.CondBr).@"struct".fields.len + new_then_len + new_else_len);
// 3. 数组已定型，此刻才借用
const other_arm = bodyOf(sema.air_extra.items, ...);
// 4. 全程 AssumeCapacity，不得再出现可增长的 addExtra/append
const new_cond_extra = sema.addExtraAssumeCapacity(Air.CondBr{ ... });
sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_arm));
```

**两条推论**：

1. **不要跨增长持有 `airViewOf(sema)`**：其 `Air.extra` 是 `ArrayListUnmanaged` 的**值拷贝**
   （ptr+len+cap）。跨增长后 `view.extraData(...)` 同样读已释放内存。
   → view/borrow 只在**紧邻使用处**创建，用毕即弃，绝不跨合成调用。
2. **可增长 `addExtra` 与 `addExtraAssumeCapacity` 的比例是嗅觉信号**：
   上游 `Sema.zig` 为 20 : 34（Assume 占多），而 `z_lower.zig` 曾为 **36 : 0**——
   这个比例本身就是「此处未按上游范式写」的证据，B1 正是从这种写法里长出来的。

**自动网（debug-only，release 零开销）**：`z_lower.zig` 内置两级运行时安全网：

- `BodyBorrow`：借用时记录 `air_extra.capacity`，取用处 `get()` 断言容量未变
  （容量单调只增，故容量变化 ⇔ 数组搬家）——把错误**定位到犯错那一处**；
- `verifyLoweredAir`：在 `expandDrive` 每轮**消费前**、以及 `zLowerFnBody` 出口，
  校验每个 body 成员的索引在范围内、每个 payload 的尾随项不越界，
  并递归各嵌套 body（实测：人为复原 B1 后，它在 `findUnskippedRec` 撞上损坏数据**之前**先触发）。

两者都由 `std.debug.runtime_safety` 门控，release 下不生成检查。改动 lowering 后
正式矩阵即为验证手段；**新写法必须保持这两张网有效**（不得为绕过断言而放宽检查）。

---

## 8. 命名纪律（2026-09-17 定案：禁不透明代号）

**背景**：本项目长期用 `item 17` / `G6` / `D3` / `T5` / `slice ③` / `L2d` / `S1` / `R1`
这类字母数字代号指代事情。它们不携带技术信息，只有写它的人当天看得懂；换人、换机器，
或过一段时间，连原作者也要翻表。更坏的实例：同一个字母在不同文档里指不同东西
（`R1` 在 `tests-reject` 里是审计规则编号，在 `wip-drain-bisect` 里却是二分轮次）。
`zpass-glossary.md` 的“旧名桥接（毕业表）”早已把 `F12` / `t7b2b` / `l2b-r-done` 一类
标为“（删除）”；本条把那个决定泛化并明确强制。

1. **禁新造代号**：不得引入 `item N` / `G1` / `D3` / `T5` / `slice ③` / `L2d` / `S1` / `R7`
   这类“字母＋序号”标签，也不得给同一个字母开新家。
2. **写事情的名字，不写编号**：写“cancel 回卷跳过用户 defer”、
   “只加两个惰性 ZIR tag 就崩的命名空间扫描崩溃”、“统一发射器的跨挂起 spill 路由”，
   而不是写 `G6` / `item 18` / `L2b`。**症状＋机理＋用例文件名**就是天然标识。
3. **编号只当交叉引用键**（可选）：确需回指旧条目时，**先实名、后括号编号**，
   如“cancel 回卷跳过用户 defer（台账 `item 17`）”；**禁止**只有编号没有实名。
4. **文件名、提交信息、分支名、对话同样适用**：文件名用事项实名
   （`2026-09-17-cancel-drain-namespace-scan-crash.md`，而不是 `…-item18-…`）。
5. **不追溯改写 dated 快照**（`docs/sessions/**`、`docs/archive/2026-08-13-progress-stage1-log.md` 旧条目保持原样，
   只加 dated 更新行；路径引用可修）；但**活文档**（`zpass-open-issues.md` 新行、
   `README.md` 索引、spec、本文件）新写内容一律实名。
6. **解码表只此一处**：历史代号的全部含义集中在 `zpass-glossary.md` 的“历史代号解码”
   一节；其他文档不得再维护第二份解码表（否则又长出新的编号体系）。
7. **回写前自检**：提交前 grep 自己新写的文本（`grep -nE '\b(item [0-9]+|[A-Z][0-9][a-z]?)\b'`），
   命中即改实名；本条对 agent 与人都适用。

## 9. 编译器源码不变式（2026-09-17 定案：ZIR 载荷表必须锁步）

**背景**：`lib/std/zig/Zir.zig` 的 `Inst.Data` 是**无标签联合**，Debug 下自带**隐式安全标签**
（实测：位于第 8 字节、1 字节宽）；该标签**不落盘**，ZIR 缓存回读时由 `src/Zcu.zig` 的
`loadZirCacheBody` 用 `Inst.Tag.data_tags[tag]` **重建**。Zig 的隐式标签是**按联合字段位置**取值，
所以 `Data` 的字段表与 `Data.FieldEnum` 成员表必须**同序同数**：这是上游的隐含约定，从未被写下来也没有检查。
一份旧 WIP 给联合加 1 个字段却给 `FieldEnum` 加 2 个成员且插在表中部，
直接导致“加两个从不发射的 tag 就全量崩溃”，而且 panic 文案在格式化越界取值时又抛 `invalid enum value`，
原文案全丢，排查了好几天。

**配方（改 `Zir.Inst.Data` 时）**：
1. 新 ZIR tag **优先映射到已存在的** `FieldEnum` 成员（fork 里 `z_call`/`z_task` 等一直是这么做的）；
2. 确需新载荷时，`Data` 与 `FieldEnum` 必须**同序号同位置**添加，
   **一律追加到末尾，禁止插入中部**；
3. 改完跑 `work/tools/check-zir-data-lockstep.py`（已接入 `work/run-reject.sh`），
   并让编译器源码编译一次 —— `Zir.zig` 里的 `comptime` 断言会在**编译期**拦下失步；
4. 布局前提（标签落在 `HackDataLayout.safety_tag` 的偏移处）由 `src/Zcu.zig` 的
   `assertSafetyTagLayout` 在运行期自检（`@sizeOf` 相等验不出偏移变化）。

