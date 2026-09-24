# 会话交接：AST 门三阶段收口（2026-09-24，公司机）

> 上一棒：`docs/sessions/2026-09-24-handoff-ast-tools.md`（AST 基础设施已落地，三阶段待做）与
> `docs/sessions/2026-09-24-handoff-overnight.md`（B 轨 → 报错权 → skip 仪器 → field-range 探针）。
> 本档覆盖：交接档所列三阶段（三处正则迁移 → expression facts → trailing arithmetic pin）全部落地。

## 0. 一页速览

* **HEAD（交接时）= `2e348f68`**，已推送（`origin` 仅 `master`）；工作区干净。
* **三阶段全部完成**（产品源码零改动，只动 `work/tools/**` 与 `docs/`）：

  | 阶段 | 提交 | 内容 |
  |---|---|---|
  | ① 三处正则迁移 | `1cedb5cb` + 档 | 三个 `parse_*` → AST 事实；client 增两个 helper；新模块 `air_source_facts.py` |
  | ② expression facts | `47f01e74` + 档 | 新事实模块（四种 kind，9 单测）；两门去正则；schema 升 2 |
  | ③ trailing pin | `b214fffb` + 档 | walk 门第四检查 `trailing_agreement`：四条约定钉双侧链 + 计数字 + 长度调用 + 关系 |

* **水线（HEAD 实测）**：`zig test` 6/6 + 9/9；Zir 锁步 25 字段；术语锚点 77/0 stale；
  **reject 49/49 十一门 rc=0**（`walk lockstep OK: tags=222 visit=217 live=222 extra_rows=33 abstain=5`、
  `air data lockstep OK: tags=222 narrow=35 overrides=35 cited=8 arms=195`）。
  产品源码未动 ⇒ **stage3 无需重建**（stamp 仍 `aa1ce00e…`，pull 后首跑会被护栏拦，别用
  `ZIG_CO_ALLOW_STALE` 绕过）。
* **唯一未做**：交接档步 4（CLI JSON golden fixture / 稳定摘要测试）——未排期，见 §4。

## 1. 工具层现在长什么样（接手先读这四个文件）

* `work/tools/zig_source_ast.zig` / `_index.zig` / `_cli.zig` / `zig_source_ast_client.py`（上一棒产物，schema 2）。
* `work/tools/zig_source_ast_facts.zig`（**本弧新增**，546 行）：词法层事实，事实只带 span，
  四种 kind = `member`（`receiver.name` + receiver run + 左邻 token）/ `index`（顶层 `+` 操作数链 +
  `is_slice`）/ `call`（callee + 顶层 `,` 参数）/ `struct_literal`（设计符名 + 赋值 value，值覆盖
  `.add`、`.@"try"` 两 token 形）。走 token 不走字符、不建第二个 parser ⇒ 注释/字符串永不入事实。
* `work/tools/source_expr_facts.py`（**本弧新增**）：查询层（span 二分 + 按 kind/receiver/callee 取事实）。
* `work/tools/air_source_facts.py`（**本弧新增**）：上游声明读取（`air_tag_docs` / `air_struct_fields` /
  `tag_name` 去引号）。
* 两个门（`check-air-data-lockstep.py` / `check-walk-lockstep.py`）：读法全部走上面三层。
  air 门只剩一条 `STRING_LITERAL_RE`（解字符串字面量 token，非结构解析）+ writer 注释按行计数；
  walk 门**零正则**，第四检查 `trailing_agreement` 读 `TRAILING_TABLE`。

## 2. 证据（接手不必重跑，但要知道结论）

* **逐 tag 中间量对拍**（旧门 HEAD 插桩 vs 新门）：`live` 222/0 差异、`extra` 38/0 差异；
  `visit` 217 中 27 处差异全是 `member: None → 真实成员名`（旧值是 `memberOperands` 正则代理，已被
  `datas` 集合覆盖 ⇒ **判定零影响**，读数逐项相同）。
* **22 条注水全部指名**（I1–I14 + T1–T6b），副本注水、真实树零改动：
  * **I6**：一行代码形注释（`items[payload + 9]`）⇒ **旧门红**（`walks [0, 9]`）、**新门绿**。整条弧的收益实证。
  * **T3/T6 首注无效**：Liveness 有**两张平行表**（`categorizeOperand` + `analyzeInst`），原 pin 只读
    `analyzeInst` ⇒ 注入落在 `categorizeOperand` 时门绿 ⇒ 扩为多读者后才红。**注水抓到的真缺口**。
  * **一次自纠**：长度词序检查首版收 span 后判 `sorted()` 恒真 ⇒ T3 假绿 ⇒ 改为按源码顺序比对词序。
* roadmap §17.30 / §17.31 / §17.32 是本弧三段完整落档（动因/形态/证据/水线/诚实记录）。

## 3. 接手命令

```sh
git pull --ff-only && git rev-parse HEAD        # 对上 2e348f68
python3 work/tools/check-walk-lockstep.py      # walk lockstep OK: ... extra_rows=33 abstain=5
python3 work/tools/check-air-data-lockstep.py  # air data lockstep OK: ... arms=195
zig test work/tools/zig_source_ast_facts.zig   # All 9 tests passed
zig test work/tools/zig_source_ast_index.zig   # All 6 tests passed
./work/run-reject.sh                           # 49/49 十一门 rc=0
```

## 4. 未做 / 待拍（与前档合并）

* **CLI JSON golden fixture**（交接档步 4）：schema 2 已有 client 校验（kind 白名单、struct 字面量
  parts/values 等长），但没有固定 fixture 钉住 JSON 形状。
* **产品侧待办**（本弧未动）：padding 回收（待拍，先算 `frame_align` 理论下界）、survey 整 body 完备性、
  B0 发布口径 5 项、`3.3.3.3.` 语义、hygiene（用户手动清）。
* **十一边对系统 Zig 0.15.2 的硬依赖**（wrapper 版本不符即 rc=1），换机器需知会。

## 5. 坑（会再踩的）

* **多行 doc 捕获**：`documentationText` 反向扫 doc 块时必须只记首次块尾（否则 `narrow` 35→11 静默变弱）。
  事实层单测 `"index a multi-line documentation block whole"` 钉住。
* **引号 tag**：Air.zig 里 `@"try"` / `@"z_call"` 是引号名，事实层 `tag_name()` 去引号后，
  air 门那条 “walk 解析出的 key 不是 Air.Inst.Tag” 才真正有效。
* **`base` 跨度**：member/index 事实的 base 是**前缀 run**（不含 `.`/`[` 自身）；无接收者时（`[]u32`、
  `[:0]`、数组字面量）给空 span，事实不假装有接收者。
* **零成本语义**：门按 span 过滤事实（函数签名的 `(` 也是 call 事实）；`unreachable` 仍是精确等值文本
  比较（全等不可被模式骗，brace 臂自带嵌套 switch 不会误配）。
* **pin 是声明式**：注入证明的是“漂移会红”，不是“门能自动算出正确链”；词元匹配用 `endswith`
  （`extra.end` 命中 `end` 类词可能过宽 ⇒ 现表用完整词且逐条注入验过）。
