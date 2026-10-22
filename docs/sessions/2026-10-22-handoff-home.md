# 2026-10-22 深夜交接（回家机 → 办公室；有意不钉四项的评估收口）

接续自 `docs/sessions/2026-10-22-handoff-night.md`（那份写的是办公室侧，水线 `affbd822`）。本段从
`e6f0788d`（那份交接自己的提交）起共 **25 个提交**：2 个动源码行为、1 个改名、1 个补测试、1 个加门、
3 个改注释/docstring，其余 17 个是台账与文档。**没有待推送的东西**。

## 一、当前状态（可直接开工）

- 仓库 `/home/zfl9/zig-co`，分支 `master`，**HEAD `ba9e5922`（与 `origin/master` 同步），工作树干净**。
- **构建指纹 `fb6fbf3c4baeac74c1de12db8c0a35e044783370a014b845d7a27af268e206f2`**，且本段已重算核对：
  当前树的重算值与 stamp 相同（`cd work/zig-src && bash -c 'source ../tools/source-stamp.sh;
  zig_co_source_fingerprint .'`）。⇒ **二进制与树相符，跑矩阵不需要 `ZIG_CO_ALLOW_STALE=1`。**
- 四条腿（注意右列：哪棵树出的读数）：

| 腿 | 本树（`fb6fbf3c…`）读数 | 备注 |
|---|---|---|
| 正例 | **189/189 子集**（kw：`yield resume cancel spawn task zcall`） | 全量 **557/557 挂在上一棵树 `fbc9e190…`**；本树因改名只跑了子集 |
| 拒降 | **70/70 ＋ 20 闸 exit 0** | `annotation cases=70 annotations=71 matched=71 uncovered=0 mismatch=0` · `duplicate diagnostics OK logs=70 error_lines=71 duplicates=0` · `pseudo residue OK` · `guards=45 covered=39 gaps=0 allowlisted=6` · `zon z keywords OK fixtures=3 refusals=2 panics=0` · `audit done: 0 findings (59 impure scopes)` · `anchors=82 searched=5 stale=0` · `spec refs 0` · `source doc refs 0 / 171 file(s) / 201 doc(s)` · `demote: loop_carried=9` · `coverage: 902 instruction(s) over 6 pin(s)` · `air data tags=222 narrow=35 overrides=35 cited=8 arms=195` · `walk tags=222 visit=218 live=222 extra_rows=34 abstain=4` · `dispatch switch=1 indirectbr=0 blockaddress=0` |
| 单元 | **69/69** | |
| 探针 | **8/8**（`perf-` 子集） | 全套 13 例仍是 12 PASS ＋ 1 例文档化崩溃（`void-switch-plain`，用户裁定保留；全套 exit 1 属预期） |

- 目录盘点：`tests/` 557、`tests-reject/` 70、`tests-probe/` 13、`tests-gen/` 156、`docs/` **202** 个 `.md`
  （其中 `docs/sessions/` **146**，含本档；上一面读数里的 `201 doc(s)` 是加本档之前的数，重跑门会读 202）。
- **工作区不入库的证据仍在本机**：`work/tmp/`（u54/u58/u59 探针）与 `work/log/` 都在 `.gitignore` 里。
  换机后需要复现的证据，按台账里的命令重造；不要假设它们跟着仓库走。

## 二、本段做完的事（按面分组，不含本档）

**源码行为（2）**

| 提交 | 内容 |
|---|---|
| `4ff3d236` | 上下文钩子校验失败只报一次：`z_ctx_validation_failed` ＋ `zGetTaskInfo` 拆薄外壳/Inner（D86） |
| `c148bb3f` | ZON 里的 `z_call` 从 `unreachable` 改为点名拒绝（D90，行为优于上游） |

**门与测试（2）**

| 提交 | 内容 |
|---|---|
| `b076f977` | 补三条钩子签名钉子（init 非函数／变参／on_finish 变参），guard 词汇表加 `ZTaskContext`（清单 35→45） |
| `6da3f01d` | 两道新门：`check-duplicate-diagnostics.sh`（同一错误行两次即 FAIL）、`check-zon-z-keywords.sh`（三 fixture，含阳性对照）；闸 18→20，两门均有牙证明 |

**改名（1）**

| 提交 | 内容 |
|---|---|
| `f22f0a02` | `zGuardRuntime` → `zFailIfComptime`（`rename-identifiers.py`，1 声明 5 调用；sweep `--except docs/` 净） |

**注释与 docstring（3）**

| 提交 | 内容 |
|---|---|
| `fed451c3` | `check-operand-audit.py` 的 docstring 改成实述（两张表交叉检查，不是独立第二意见） |
| `f54c5f63` | `zCheckReservedTaskStore` 的 doc 改正：逃逸只有类型擦除与绕过 `storePtr2` 两件（D91） |
| `27802b4d` | ZonGen 里那句注释改成说"为什么这条臂可达" |

**台账与文档（17）**：`355bb2d6`（z 前端阶段实述）、`dc4a16f2`（上游文件 z 残差逐 hunk 审计）、
`43b7bc5e`（重复钩子诊断入账）、`81b5492f`／`e0057451`（处置表补 D69–D90）、`b003f45e`（D86 重写＋水线）、
`fa5751bf`／`e3b4a99e`（U54 对账单元＋D91/D92 表行）、`53ac0e69`（纯注释不重建的代价）、
`2d25b72d`（改名文档）、`85eddd5a`／`82c4b693`（D93/D94 两个记录缺陷）、`58d3801c`（换机重建与文档计数）、
`1f9a08a2`／`63e53aa8`／`fbc8227f`（评估节 ＋ D95–D99 ＋ 表行）、`ba9e5922`（D96/D98 收回）。

## 三、审读进度

- 第一轮 U1–U24 逐行完成；第二轮本机 U25–U37，办公室 U38–U53；**U54 是对账单元**（本机只实测 U39 的
  承重结论，不重读），发现 D91/D92。
- 台账 `docs/review-zlower.md`：**发现编号到 D99**（含 4 条为记录缺陷）。处置↔提交对照表已覆盖除
  **20 条第一轮"批次名"条目**之外的全部发现（那 20 条见 D94，批次名在 git 里不可检索，仍是待办）。
- D95–D99 五条里 **D96、D98 已被用户裁定收回**（判词保留原文 ＋ 日期订正段），其余三条待处置。

## 四、本段的实质结论（跨机对齐用）

**1. D86 的机理被实测钉死，先前的结构性解释作废。** 重复诊断不是 `analyzeNavRef` 重入：`@spawn` 与
`@yield` 两个独立体各调一次 `zGetTaskInfo`（深度都是 1，实测 2 次入口）。修法是"一次性记录"：
失败记在 `zcu.z_ctx_validation_failed`，后到者只带 `error.AnalysisFail`（只带轨迹、不复述错误），
`OutOfMemory` 不置位。读数：两个重复变体各剩 1 条，`rej-spawn-ctx-on-finish-zfn` 从 2 条降到 1 条。

**2. 两道新门的理由值得记住**：注解门容忍"未被认领的错误行"——这正是 D86 存活那么久的原因，所以
另开一门直接盯"同一错误行出现两次"。门的牙都用合成/修前反例证明过。

**3. 四项"有意不钉"的评估结论（本节是本段的主要产出，详见台账评估节）**

| 项 | 判词 |
|---|---|
| `main.zig` 的 `-fno-llvm`/`-fno-lld` 静默忽略 | **设计如此**（用户裁定）：本仓 0 处传该旗标；fork 只有一条后端/链接器路，旗标是兼容入口，报错会打断上游脚本；`--help` 是上游原文，保持不动以便对读。缺的只是"写进不钉清单并写理由"——已补。 |
| `dev.zig` 的 `llvm_only` 矩阵 | 合理但**失败方向 open**（D97）：`else => Env.full.supports(feature)`，上游新增后端特性会默认通过。 |
| `Config.zig` 强制 LLVM/LLD | 合理；注释里"无 LLVM 支持的目标仍优雅报错"造不出触发器，属过度承诺。 |
| `zig_llvm.cpp` 的 `assertions_on = true` | 合理但**零读数**：它是 ReleaseFast 下唯一的 IR 验证，被包回 `#ifndef NDEBUG` 无人知晓。建议 10 行源码形状门。 |
| `PerThread.zig:2850` 的 `std.debug.panic` | **合理**（原判词收回）：`ice` 是 `z_lower.zig` 的私有身份且前缀指名 z_lower；上游无 ICE 助手，其惯用法就是 `@panic` ＋ 模块自己的话。Q1 分桶定的是身份，不是机制。 |
| `AstRlAnnotate` 的 6 个 z 分支 / 四个被裁后端 ＋ `c.zig` 的 `unreachable` | 合理，零行动（前者不在编译路径且 switch 穷尽性兜底，后者结构上编不进来、风险由 `dev.zig` 承担）。 |
| guard allowlist 六条 | 策略正确，但**证据是散文**（D99）：没有一条写出"由哪个 `rej-*` 保证它不可达"。 |
| `@spawn` 第四参的 arity 文案（D88） | **正确，维持**：规则本身有钉（`rej-spawn-ctx-init-required`），未钉的只是上游 coercion 的句子；钉它等于把别人的措辞当自己的契约。 |

**4. 最重要的一条新发现 D95：operand audit 对 z tag 是零覆盖，不是"同源打折"。**
`z_lower.zig` 的 `auditSkips` 第一项就是 `tagIn(&zpass_tags, tag)`，而 `zpass_tags` 是十个 z tag 全体。
实测：审计门日志里 `tag=z_*` 渲染 **0 条**（上游 tag 857 条）——
`grep -rhoE 'rendering [0-9]+/[0-9]+ tag=z_[a-zA-Z_]+' work/log/gate-operand-audit | wc -l` ⇒ 0。
而工具 docstring 把 z 打印臂称作"仍能抓漂移"的地方。`auditSkips` 的注释只解释了容器族与 `br`/`repeat`，
**没提 z tag**。附带观察：`z_label`/`z_br` 打的是 `id=N`（不是 `%N`），`z_condbr` 才是值引用 ⇒ 跳过集
本可窄到 `{z_label, z_br}`。

**5. 系统性结论**：三种钉子（门／语料／结构）的分布是合理的，但"结构"这一档目前全是散文断言
（"这些后端编不进来""这个文件没人调用""这个常量恒为真"）。它们都是十来个字符就能读出来的源码形状：
**结构断言应当写成结构检查，否则它只是"某人某天读过一遍"。**

## 五、办公室第一件事

按这个顺序，前两步是"把状态对齐到同一棵树"，第三步才是新工作。

1. **核指纹**（30 秒）：`cd work/zig-src && bash -c 'source ../tools/source-stamp.sh;
   zig_co_source_fingerprint .'`。等于 `fb6fbf3c…` 就说明二进制与树相符；不等就先 `./work/build.sh`。
2. **四条腿全量**，把水线归位到同一棵树：`./work/run-tests.sh` → `./work/run-reject.sh`（看 exit 与
   20 闸读数）→ `./work/run-unit.sh` → `./work/run-probe.sh -j8 perf-`；随后更新
   `docs/zpass-open-issues.md` 的水线表（连代码树指纹一起写）。**一次 bash 一种任务，别拼。**
3. **D95 实验**（唯一能出读数的待处置项，需要两次重建）：
   - 改 `auditSkips`，把跳过集窄到 `{z_label, z_br}`（`zpass_tags` 里的六个值操作数 tag 放回来）；
   - `./work/build.sh` → `python3 work/tools/check-operand-audit.py`；
   - 若有分歧 ⇒ 是实打实的 walk/printer 漂移，先修再收；若无分歧 ⇒ 把六个 tag 的覆盖留下来，
     并在 `auditSkips` 的注释里写清"标签类为什么仍然跳"；
   - 还原仪器 → 再 `./work/build.sh` → **核指纹并更新水线**。
4. 其余待办（都不需要先做架构决定）：`assertions_on` 源码形状门（10 行）；D97（`llvm_only` 意图单测或
   comptime 枚举断言）；D99（allowlist 六条各引一个 `rej-*`，门断言存在）；D94 的 20 条第一轮表行。

## 六、关键路径与纪律速查

- **引擎**：`work/run.sh`（后端，直接跑会报错）、`run-tests.sh` / `run-reject.sh`（附带 20 闸）/
  `run-unit.sh` / `run-probe.sh -jN` / `run-gen.sh`；关键词是 OR 子串。工具链 `./zig`（symlink → stage3，恒 Debug）。
- **门禁各自的运行根**：门脚本自己设 `ZIG_CO_RUN_ROOT=work/log/gate-*`，不踩矩阵的日志；
  `work/log/run-tests` 按相对路径指向最近一次运行（含私有根下的）。
- **台账**：`docs/review-zlower.md`（唯一发现记录处，D1–D99）、`docs/zpass-open-issues.md`（水线读数的
  家）、`work/tools/README.md`（工具登记，新工具必须登记）。
- **纪律**（本段全部照办，明天继续）：文件修改只用 edit/write 工具（python 只做只读定位）；禁止 `/tmp`，
  用 `work/tmp/` 与 `work/log/`；源码/注释/日志/提交全英文，中文只在对话与 `docs/`；禁阶段标记与不透明
  代号；行宽 ≤110；改名只走 `work/tools/rename-identifiers.py` 并 `--verify-sweep`；**测试即规约**（a
  legitimate test that fails indicts the product）；纯注释改动不重建——代价是 `run.sh` 陈旧判定 exit 2，
  跑矩阵须显式 `ZIG_CO_ALLOW_STALE=1`（这是该变量的用途，不是绕过检查）；探针先 `tests-probe/` 或
  `work/tmp/uNN/`，PASS 后带断言转正；指纹跨机可比靠 `LC_ALL=C`；发现要进台账并在对照表有行。
- **不要去“修”的东西**：`work/zig-src/doc/langref.html.in`（上游材料）；`nosuspend`/`suspend`/`resume`
  是 0.10.1 时代的惰性遗留标记（台账里有裁定，`b` 为“保留不处置”）；`tests-probe/void-switch-plain.zig`
  也是用户裁定保留（它会把上游同版本编译器一起崩，属文档化的对照）。
- **台账纪律**：发现只进 `docs/review-zlower.md`，追加日期行、不改旧记录；sha 写错时用一个小补正提交；
  判词被推翻时同样用日期订正段（本段的 D96/D98 就是范式）。
