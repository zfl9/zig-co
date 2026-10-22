# 2026-10-22 晚交接（办公室 → 回家机；第二轮复核收尾：源码面剩余单元 ＋ 门禁/工具/引擎/构建四层地基）

接续自 `docs/sessions/2026-10-21-handoff-late-night.md`（水线 `e3e855d9`）。本段从 `e3e855d9` 起，
把第二轮复核从源码面推到**门禁、纪律工具、矩阵引擎、构建地基**四层，产出 54 个提交，其中 5 个动源码
（2 个真行为、3 个注释）、7 个动工具/测试/脚本。

## 一、当前状态（可直接开工）

- 仓库 `/root/zig-co`，分支 `master`，**HEAD `affbd822`（与 `origin/master` 同步），工作树干净**。
- **构建指纹 `226f744132827d23a03d9a2bc281ac69b256df6eb50dc1cf47c2607c7f5ef64e`**
  （`cat work/zig-src/build/stage3/.source-stamp`；本段最后一次重建是「指纹范围」修正
  `e9e36480`，此后提交全是文档）。
- 该指纹下**四条腿实测**（腿的定义与判词见 `docs/conventions.md` §2／§3）：

| 腿 | 读数（退出码） |
|---|---|
| 正例 | **557/557**（`run-tests.sh`，exit 0） |
| 拒降 | **67/67 ＋ 电池全绿**（`run-reject.sh`，exit 0）：`annotation check: cases=67 annotations=68 matched=68 uncovered=1 mismatch=0` · `pseudo residue OK` · `guards=35 covered=29 gaps=0 allowlisted=6` · `audit done: 0 findings (59 impure scopes)` · `anchors=82 searched=5 stale=0` · `spec refs 0` · `source doc refs 0 occurrence(s) over 171 source file(s), 200 doc(s)` · `demote: loop_carried=9` · `coverage: 902 instruction(s) over 6 pin(s)` · `air data tags=222 narrow=35 overrides=35 cited=8 arms=195` · `walk tags=222 visit=218 live=222 extra_rows=34 abstain=4` · 投递阶梯 `zcall-result-three-tier direct=1 stack=2 frame=1`／`value-block-slot-ladder stack=1 frame=1`／`yield-slot-ladder direct=5 frame=2` · `carried: pseudo=2 container=2 spill=4` · 调度形状 `switch=1 indirectbr=0 blockaddress=0`（`plain functions skipped: ['main']`） |
| 单元 | **69/69**（`run-unit.sh`，exit 0） |
| 探针 | 全套 13 例：12 PASS ＋ **1 例文档化的崩溃对照** `void-switch-plain`（`tests-probe/README.md` 明写它把**上游同版本编译器**也一起崩掉，`airSwitchBr` 的 void 操作数守卫），所以 `run-probe.sh` 全套 **exit 1 属预期**；性能类 `run-probe.sh perf-` **8/8 exit 0** |

- 目录盘点：`tests/` 557 例、`tests-reject/` 67 例、`tests-probe/` 13 例、**`tests-bug/` 现已无 `.zig`**
  （全部转正或升入正例/拒降）。

## 二、本段做完的事（按面分组，不含本档）

**源码修正（行为面，4 个）**

| 提交 | 内容 |
|---|---|
| `84c5155f` | 证明 spawn 展开不会改变已发布帧里的内容（此前只证明"帧存在"） |
| `7c982d6b` | 先读 drain 锚点、再分析 drain 体（顺序反了会把重写后的形状读成原形） |
| `01bb6438` | `on_finish` 之类 hook 的依赖环改成**点名该 hook**，不再报"依赖环" |
| `730c7a56` | `entry` 字段的校验从"是指针"升级为"签名相符"（少写一级参数会静默错位） |

**源码注释（3 个，行为零变化）**

| 提交 | 内容 |
|---|---|
| `e904d5ca` | 停用已久、按形状驱动的旧管线不再被描述成现行 |
| `ecd14c33` / `920947c3` / `08fd195b` | liveness 豁免归属到 `!air.hasZTag()` 这道闸；六个后端兜底注释统一成同一句实述；五张 z 侧表的锁说明改成"今天无竞争、锁留给将来并行队列" |

**门禁／测试／工具／引擎／构建（7 个）**

| 提交 | 内容 |
|---|---|
| `bfb4363d` | guard 覆盖的词汇表补 `@Task`（此前五条 `@Task` guard 在门外，其中 `@resume/@cancel` 操作数检查**根本没有钉子**）；补两条钉；判据补"反向前缀"；residue 门与覆盖门各加"谓词失效即失败" |
| `f1f7fd7f` | `tests-reject/README.md` 的处置表改回"索引"（原表头写 24 files／实际 67 例，且一行在钉一个已被特性删除的拒绝） |
| `99eb0861` | 13 个活测试不再声称"z_fn 的推断错误集被拒"（该限制 2026-09-28 已毕业） |
| `d7dea0bc` | 借用审计删掉两条**已死规则**（锚点 `bodyOf` 早在 `08045ff8` 就被 `borrowBody` 取代），清死名字，并加八条**锚点门限** |
| `d4dda88e` | 重命名工具新增 `--verify-sweep`：证明旧名已从**全仓**消失（`git ls-files` ＋ `--except`） |
| `305fd298` | 引擎：私有 `RUN_ROOT` 的运行不再把"最新运行"链接指成悬空；过滤零命中从 `exit 0` 改为 `exit 2` |
| `e9e36480` | 指纹范围从"只扫 `*.zig`"改为**编译器全部构建输入**（`src`／`lib/std`／`lib/compiler`／`build.zig`／`build.zig.zon`／`CMakeLists.txt`，全部文件类型；712→936 文件） |

其余提交都是 `docs/review-zlower.md` 的单元记录与处置（含 `docs/z-guide.md` 的 `nosuspend` 注记
`1f3d2a10`、`docs/zpass-open-issues.md` 里两条任务类型槽发布方式的说明 `a35356f7`、以及几次"处置行里 sha 写错后补正"的
小提交）。

## 三、审读进度

- **已读单元**：源码面（`z_lower.zig` 全量、Sema 的 z 面、AstGen 的 z 面、AIR 支撑面、后端面、类型身份、
  状态面、支配/布局签名/展开管线）＋ 门禁面（校验电池与注解、guard 覆盖、两道锁步门）＋ 纪律工具
  （源码索引/表达式事实/重命名）＋ 引擎面（`run.sh`）＋ 构建面（`build.sh`、`source-stamp.sh`）。
- **发现**：从第一轮至今的 85 条发现**全部处置完毕**（本段处理最后 24 条；编号与覆盖面以台账顶部的表为准）。台账 `docs/review-zlower.md`（只追加），
  顶部覆盖表是活索引；`docs/review-report.md` 是冻结报告，不再动。

## 四、本段四类问题的实质（回家对齐用）

1. **"证明得不够"而不是"证明错了"**：`84c5155f`（帧内容）、`730c7a56`（入口字段签名）都是把自检从
   "存在性"升到"内容相符"。这类缺口的共同味道是：**断言写的是弱命题**，读起来像已覆盖。
2. **顺序即语义**：`7c982d6b` 的 drain 锚点必须**先**读——展开会改写 drain 形状，之后再读就是把重写结果
   当成原形。同族的还有 `planWalk` 必须在 `lowerTries` 之后（上一份交接）。
3. **锚点/词汇的静默腐化**（本段最大一类）：门禁与工具都靠**文本锚点**工作，而被锚定的名字会被重命名。
   `d7dea0bc`（`bodyOf` 消失两年规则还在）、`bfb4363d`（`@Task` 不在词汇表）、`f1f7fd7f`（表里钉着已删
   案例）都是这条；对策统一为"**谓词失效必须响亮**"（门限/反向判据/`--verify-sweep`），不再靠人记得。
4. **可信度链条本身要可证**：`e9e36480`（指纹漏掉 C++／`lib/compiler`／`CMakeLists.txt`，陈旧编译器被判
   可信）、`305fd298`（引擎的"最新运行"链接与零命中退出码）都是"我们用来判断结果可信的机制"出问题——
   它们沉默时，所有下游读数都跟着错。

## 五、回家第一件事

1. **继续审读**：下一单元提议＝**上游文件 z 残差逐 hunk 扫尾**：`git diff master -- src lib/std`，把尚未
   逐个读过的 hunk 过一遍（`Air/Liveness.zig` 与 `Air/Liveness/Verify.zig` 的 z 位处理、`Air/types_resolved.zig`、
   `codegen.zig` 的 `wantsLiveness`、`Air.zig`/`InternPool.zig`/`Zcu/PerThread.zig` 的剩余 hunk、
   `lib/std/zig/{AstGen,Zir,tokenizer}.zig` 的 z 新增）。要回答的问题只有一个：**每处上游文件里的 z 改动，
   是否都被门禁或探针钉住**。
2. **待定项（上一份交接 §五.4 遗留，仍然开着）**：`tests-probe/void-switch-plain.zig` 是**故意**保留的
   崩溃对照（上游同版本也崩），但它让 `run-probe.sh` 全套永久红。三个候选：搬去（现已空的）`tests-bug/`；
   或给引擎加 `// crash: expected` 约定；或维持现状（靠行名区分）。
3. **两个观察项（不是缺陷，别顺手改）**：
   - 表达式事实层不产出 `[_][]const u8{…}` 这类形状的列表事实（回退在 `l_bracket`／`const` 处停住），
     今天没有消费方依赖它；walk 门的标签表是 `[_]Air.Inst.Tag{…}`，缺形状时会显式失败。
   - `build.sh` 的 ast 预检用 `git status --porcelain | awk '{print $2}'`，遇到重命名条目
     （`R  old -> new`）会取到**旧路径**，于是预检在 "ast-check 找不到文件" 处失败——响亮但会误报一次。

## 六、关键路径与纪律速查

- 仓库 `/root/zig-co`；fork 在 `work/zig-src`；编译器 `work/zig-src/build/stage3/bin/zig`。
- 矩阵：`work/run-tests.sh` / `run-reject.sh` / `run-probe.sh`，参数 `[-jN] [关键词…]`（关键词是 OR 子串）；
  `work/run.sh` 是**引擎**，直接跑会报错。拒降腿自动附带 14 道闸。
- **纯注释改动不重建、不跑腿**（本段新裁定，记在台账里两条锁说明的处置里）；改了源码才需要重建＋四条腿。
- 重命名：`python3 work/tools/rename-identifiers.py --file F --map old=new`，全部改完后
  `--verify-sweep old[,old…] [--except docs/]` 收尾（扫不干净就红）。
- 门禁脚本各自用私有 `ZIG_CO_RUN_ROOT=work/log/gate-*`；`work/log/run-tests` 现在按**相对路径**指向最近
  一次运行（包括私有根下的）。
- 不要改 `work/zig-src/doc/langref.html.in`（上游材料）。
- `nosuspend`／`suspend`／`resume` 是 0.10.1 时代的惰性遗留标记（台账里 `nosuspend` 的裁定 b），**不要"修"它**，
  也不要往 langref 里写。
- 台账纪律：发现只进 `docs/review-zlower.md`，追加日期行，不改旧记录；处置行里的 sha 写错时用一个小
  补正提交（本段出现过两次，别惊讶）。
