# 2026-10-25 晚交接（家 → 办公室；坏味道弧收尾 ＋ `emitBody` 拆分 ＋ 注释全文普查）

接续自 `docs/sessions/2026-10-25-zlower-smell-census-second-pass.md`（水线 `1ed7d8bf`）。本段从
`e056b5f9` 起，做的事分三块：把第二轮坏味道普查的**三个检测器**推广到全仓、判掉悬着的 **S4**
问题、把 `emitBody` 拆开、判掉 `visit` 该不该拆、最后**全文普查了一遍注释**。产出 9 个提交，
其中 2 个动源码。

## 一、当前状态（可直接开工）

- 仓库 `/home/zfl9/zig-co`，分支 `master`，**HEAD `13fdca03`（与 `origin/master` 同步），工作树干净**。
- **构建指纹 `0bd84055d0563159927e51f4e2969f0a71d87b74d5e267836b1a1edc6ba769b7`**
  （`cat work/zig-src/build/stage3/.source-stamp`）。本段最后一次重建是 `44320f36`，此后提交全是文档。
- 该指纹下**四条腿**：正例 **558/558**、拒降 **70/70 ＋ 23 闸**、单元 **70/70**、探针 12 PASS ＋
  **1 例文档化崩溃对照**（`void-switch-plain`，`run-probe.sh` 全套 exit 1 属预期）。
- 目录盘点：`tests/` 559、`tests-reject/` 70、`tests-probe/` 15、`tests-gen/` 156、
  **`tests-bug/` 与 `tests-fail/` 均为 0**（全部转正）。
- 台账 `docs/review-zlower.md` **D1–D148 无缺号**。

## 二、本段做完的事（9 笔已推，不含本档）

| 提交 | 内容 |
|---|---|
| `92d8d7ee` | 三个新检测器横扫**我们改过的 16 个文件**（113k 行）：`small copies`／`orphan docs` **全 0**，含 `AstGen.zig`（14,431 行）。上游命中（`llvm.zig` 19、`Sema.zig` 8、`Zcu.zig` 2）逐个核过是上游形态 |
| `5a0ee0ac` | 删死字段 `Emitter.result_ty`（字段-方法矩阵测出零读者，构造后从不读取） |
| `9adaee60` | **S4 判定**：`Emitter` 不是阶段混住（八个字段被 5–8 个方法读＝一个阶段的宽上下文） |
| `3d4f4912` | **`emitBody` 拆分**：321 → **136 行**，嵌套 8 → **6 层**，七个大臂抽成方法；门跟进一跳委托 |
| `8bbdf327` | 拆分决策记录（为什么停 6 层、为什么门只跟一跳） |
| `0a55adfa` | **`visit` 判定不拆** ＋ 四处样板消除**试过后回退**（见下） |
| `a2b0fabc` | 3 处过时注释（`max_body_nesting` 的旧数字、孤儿文档、不指名的引用） |
| `44320f36` | 2 处注释（`ZSpawn` 字段名写成局部变量名、"recorded open decision" 已不成立） |
| `13fdca03` | 注释普查记录 |

## 三、本段的判断与教训（复用价值最高）

**① "该不该拆"不是行数问题。** 为判 `visit` 写的行数探针**连续错两次**：先把 209 个 tag 标签行
当成 209 个臂，再把标签行算进前一个臂的体里（"41 行的大臂"其实是一行调用）。结论靠**读完全部
361 行**得到：其中约 **290 行是 tag 标签**，真正的代码约 70 行，20 个臂是**同一个动作**作用在不同
`Air.Inst.Data` 布局上，而 `emitBody` 的臂是 20 种**不同动作**。前者拆是"把一个动作切成二十份"。

**② 重复可能是判据的载体。** `aggregate_init`／`assembly`／`shuffle_one`／`shuffle_two` 四处累积
循环确实几乎逐字相同，抽成 `walkRefTable(base, count, ctx)` 后**构建通过、558/558 也通过**，但
`check-walk-lockstep.py` FAIL 并点名四处：它 pin 的是 **`visit` 臂体里 `items[...]` 的表达式链**，
读取搬进 helper 后臂体只剩一次调用、`count` 是运行时值，门再也无法静态确认读了哪些槽——而那正是
它存在的目的（walk 读错槽＝静默错值）。**已回退**，指纹回到当时的 `cc892575`。

**③ 门的粒度要论证，不能靠"更严更好"。** `check-body-container-lockstep.py` 原先只在臂体里搜
`emitChild(`／`emitBody(`／`emitSwitch(` 判"这个 tag 是否展开 body"。`emitBody` 拆分后臂体变成一行
委托，它会把 `cond_br`/`try` 读成不展开。**试过跟随整条调用链，FAIL 更严重**：顺着
`emitCallArm → emitStation → emitChild` 会把 `z_call` 判成 body 容器（`emitStation` 铺子体入口是全
站点共用的机器），门的区分力归零。最终**一跳**，语义是"这个臂把活交给的那个助手是否展开"。
变异验证：删掉 `emitCondBrArm` 里两处 `emitBody` ⇒ 门 FAIL 并点名 `cond_br`。

**④ 仪器这一轮四次被自己的输出纠正**（共同判据：**结果太整齐就怀疑仪器**）：
`ty/type` 只给计数 ⇒ 误导；`Capacity` 里的 `ty` ⇒ 202 假阳性；字段矩阵 `span()` 用全局 `masked`
收 region 内偏移 ⇒ 伪造出"10 个字段无读者"；注释方向检查把 `frame`/`body`/`visibility` 当符号 ⇒
9 条全假。最后一条收紧到只认 backtick 后归零。

**⑤ 注释没有门。** 5 个发现全是"写的时候对、后来别的改动把它落下了"：常量从 256 改 1024 而实测
数据只进了提交信息；一段说明搬走时漏了一行；引用的脚本后来多了几个兄弟；局部变量改名后注释停在
旧名；一个待办做完了注释还留着待办口吻。**门守的是代码**——除了 `check-section-map.sh` 守导航图、
`check-walk-lockstep.py` 间接守了 `visit` 的臂。

## 四、下一步可选方向

1. **回 `z_lower` 主线**。功能面已无欠账（roadmap／活台账／性能基线全是"已落地"），decline step
   名单几乎全是内部不变量，剩余工作面只有结构面。
2. **其它文件的注释普查**。方法与判据见本档 §5，`Zcu.zig`／`Air/Liveness.zig`／`Air/Legalize.zig`
   都还没做过。
3. **短注释逐条读**。本段逐块核对了 **183 个 ≥5 行的注释块（1,489 行 / 2,772 行的 54%）**；剩下约
   **1,283 行是 1–4 行的短注释**，只被机械维度覆盖，没有逐条人工读。

## 五、复现命令与判据

```bash
cd /home/zfl9/zig-co
cat work/zig-src/build/stage3/.source-stamp    # 水线指纹
bash work/build.sh                             # 重建（约 7 分钟，阻塞跑）
bash work/run-tests.sh                         # 正例 558/558
bash work/run-reject.sh                        # 拒降 70/70 ＋ 23 闸
bash work/run-unit.sh                          # 单元 70/70
bash work/run-probe.sh                         # 探针 12 PASS ＋ 1 例文档化崩溃
python3 work/tools/check-walk-lockstep.py      # tags=221 visit=217 live=221 extra_rows=34 abstain=4
python3 work/tools/check-body-container-lockstep.py
python3 work/tools/check-tag-placement.py
bash work/tools/check-section-map.sh           # sections=17
grep -cE '\|\| status=1$' work/run-reject.sh   # 闸数 = 23
```

**注释普查的五个机械维度**（探针没纳入版本控制，需要时按本描述重写，约 100 行 python）：

1. **backtick 符号存在性**：注释里 `` `name` `` 的 head 在本文件代码段和全树都找不到 ⇒ 列出。
2. **符号方向**：注释里 `` `sym` above/below `` 且 `sym` 定义在反方向 ⇒ 列出。**只认 backtick**，
   否则 `frame`/`body` 这类普通词会造假阳性。
3. **冗余**：注释与其下一行代码的内容词（去停用词）重叠 ≥3 且过半 ⇒ 列出。
4. **引用路径**：注释里 `work/…`、`src/…`、`lib/…` 的路径是否存在。
5. **结构计数陈述**：数词 + 结构名词（arm/reason/field/step/slot/table…）⇒ 列出 97 条供人工核。

**逐块人工读的方法**：用 `awk` 提取连续 ≥5 行的注释块连同其后的声明行，一批 100–180 行，对着代码
核对契约；可疑的才深入。本段共 15 批。

## 六、边界与诚实记录

- 本段**没有**改动任何行为：`emitBody` 拆分是纯搬移（方法体＝臂体换缩进），四腿前后一致。
- `visit` **不是**"看不完所以不拆"，是判定它**不该拆**（理由见 §3①）。四处样板也**不是**"懒得
  改"，是门的判据要求它们留在原地（§3②）。两条都写进了台账 D147。
- 注释普查**只覆盖了连续 ≥5 行的块**（§4③），短注释没逐条读。
