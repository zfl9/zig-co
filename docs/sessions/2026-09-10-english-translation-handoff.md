# 英文翻译交接：源码中文化清零（2026-09-10）

> **专项交接**（与 `2026-09-10-handoff-evening.md` 并列）。本文件只讲**语言清理**这条线：
> 做了什么、怎么验的、还剩什么、怎么续。
> 政策依据：`AGENTS.md §1`（源码/注释/日志/提交全英文）＋用户本轮令
> 「中文只允许出现在和我的对话以及 `docs/` 下的中文文档」。

## 1. 结论速览

**全仓源码（`tests*/`、`work/zig-src/src/`、`work/zig-src/lib/std/zig/`）中文已清零。**
共 **1552 行**中文注释译为英文，分 4 批落地，每批独立提交、独立验证。

| 批次 | 范围 | 中文行 | commit |
|---|---|---|---|
| 1 | `tests-probe/*.zig`（124 探针头） | 412 | `27c207a2` |
| 2 | `tests-reject/` ＋ `tests-bug/`（15 文件） | 35 | `7f0e572f` |
| 3 | 编译器源码 z-pass 注解（16 文件） | 109 | `0867a87c` |
| 4 | `tests/*.zig`（278 文件 / 321 用例集） | 996 | `12f45c47` |
| — | 小结：`work/tools/` 工具入库 ＋ 记档 | — | `93124eb7` |

批次 3 覆盖文件：`Sema.zig`、`AstGen.zig`、`Zir.zig`、`Parse.zig`、`Ast.zig`、
`AstRlAnnotate.zig`、`BuiltinFn.zig`、`ZonGen.zig`、`InternPool.zig`、`Type.zig`、
`Air/Legalize.zig`、`Air/print.zig`、`Air/types_resolved.zig`、`Zcu/PerThread.zig`、
`codegen.zig`、`codegen/c.zig`（＋各 arch CodeGen 桩）。

## 2. 方法与工具（可复现）

### 2.1 四步流程

1. **建表**：剥离注释后 tokenize → 提取所有含中文的行 → 去重成「原文表」（唯一行）。
2. **翻译**：逐行产出等长「英文表」，**原文 1 行 ↔ 英文 1 行**（硬约束，见 §4）。
3. **落地**：断言脚本按表替换（`work/tools/apply-comment-map.py`）。
4. **折行**：单独一轮，只折 >110 列的行（`work/tools/wrap-comments.py`）。

### 2.2 工具（已入版本控制，`work/tools/`）

| 工具 | 用途 |
|---|---|
| `comment-align.py` | **DP 序列比对**：源表 vs 译表，报告「缺译 / 多译」，`--dump` 输出带 `@@MISSING@@` 占位符的对齐表 |
| `apply-comment-map.py` | 按平行表替换；6 条断言（等长、无残留、代码逐字不变、行数不变、唯一命中、原子写） |
| `wrap-comments.py` | 折行；`--only-added` 只折 `git diff` 新增行（避开上游既有超长行） |

用法示例：

```bash
# 提取 → 翻译 → 对齐校验 → 落地 → 折行
python3 work/tools/comment-align.py work/tmp/src.txt work/tmp/en.txt --dump work/tmp/aligned.txt
python3 work/tools/apply-comment-map.py work/tmp/src.txt work/tmp/aligned.txt 'tests-probe/*.zig' --expect 412
python3 work/tools/wrap-comments.py --only-added 'tests-probe/*.zig'
```

> 注：`work/tools/*.py` 遵循 `docs/conventions.md §1`（取证脚本必须落在项目内且入库）；
> 中间的 `*_cn.txt` / `*_en.txt` 表是**过程产物**，放 `work/tmp/`（gitignore）即可，消费完即弃。

## 3. 验证证据（每批都过）

| 检查 | 手段 | 结果 |
|---|---|---|
| **代码逐字未变** | 剥注释后比对非空行（HEAD vs 工作区） | 418 文件全部一致 |
| 无中文残留 | `grep -c '[一-龥]'` 全仓源码 | 0 行 |
| 行数未变 | 前后 `split('\n')` 长度比对 | 一致（折行前） |
| 超长行 | 新增行 ≤110 列（避开上游 17 处既有超长行） | 0 处超限 |
| 行为未变 | `./work/run-probe.sh` 全矩阵 | **111/13/0/0**（`work/log/run-probe-0910-183831.log`） |
| `tests/` 语料语法 | ast-check 全量 | 与 HEAD **逐字相同**（315 失败＝**存量旧 API**，非本次引入，已用 HEAD 版本对照证实） |

## 4. 教训（写进流程，第二次别再踩）

1. **1 源行必须对应 1 译行。** 翻译时顺手合并/拆分相邻行，会让**其后所有行静默错位**——
   位置式抽查（逐点抽样）发现不了。本轮踩了 **3 次**（探针批、tests 批 2 次）。
2. **定位靠序列比对（DP），不靠肉眼。** 签名 = ASCII 标识符集合（去掉停用词后求交），
   `source_only=N / target_only=0` 即「只缺译文」，据此重排并补齐。工具已入库
   （`comment-align.py`），下次直接用。
3. **折行必须在替换落地之后单独一轮**，且折行会插行 → 之后一切**索引式**校验失效，
   必须改用「代码保真」类内容式断言。
4. **中文藏在字符串字面量里**（`tests/errset-error-path.zig` 的 debug 消息）不在注释里，
   「取 `//` 之后」的假设会崩，需单独处理（本轮 `--literal` 机制）。
5. **不可断词的单行无法折行**：工具会**拒绝写入并响亮报错**（文件不被破坏），
   这是正确行为，别改成静默跳过。

## 5. 剩余工作（已于 2026-09-11 结清）

原先列为待决的 4 个文档已由后续提交译为英文（`9cf999b2` 等）。2026-09-11 复核确认：

| 文件 | 中文行 | 状态 |
|---|---|---|
| `tests-probe/README.md` | 0 | ✅ 已英文（142 行） |
| `tests-reject/README.md` | 0 | ✅ 已英文（86 行；同期由 `tests-fail/` 改名而来） |
| `tests-bug/README.md` | 0 | ✅ 已英文（64 行，全 ASCII） |
| `README.md`（仓库根） | 54 | ✅ 保留中文——**用户 2026-09-11 明确中文允许范围：`docs/`、`ref/`、根 `README.md`** |

复核手段：`git ls-files` 逐文件扫 Han 字符，排除 `docs/`、`ref/`、根 `README.md`
后**仅 `work/zig-src/**` 有意命中**（vendored 上游 Zig 0.15.2 树：unicode 表、测试数据、
wasm/tzif 二进制等，非本项目文件，不得改动）。

**非 ASCII 残留（非中文，无需处理）**：`§` 符号（`tests-probe/README.md` 4 处、
`tests-reject/README.md` 2 处）——`docs/` 63 个文件、上游 `src/dev.zig` 同样在用，属项目惯例。
唯一例外是 `tests-probe/README.md` 的一个 en dash（`§7.40–§7.53`），已按先例
`b94e8569`（源码内非 ASCII 破折号 → ASCII）改为 `-`。

## 6. 怎么续（已结清，仅存档查考）

```bash
cd /root/zig-co
git log --oneline -6                     # 确认 HEAD
python3 work/tools/comment-align.py --help
# 复核：允许清单（docs/、ref/、根 README.md）之外不得有中文
git ls-files -z | grep -zv '^docs/' | grep -zv '^ref/' | grep -zv '^README.md$' \
  | xargs -0 grep -lP '[\x{4e00}-\x{9fff}]' 2>/dev/null   # 期望只命中 work/zig-src/**（上游）
```

若末尾选项定为译为英文：提取中文行 → 建平行表 → `comment-align.py` 自检 →
`apply-comment-map.py` 落地 → `wrap-comments.py` 折行 → 通读 diff →
提交（`docs(<scope>): translate ...`）。

本条线与 `z-pass` 矩阵无关；**phase-2（IR 指令会计＋spill/promote 收紧）不受阻塞**。

## 7. 当前状态

- **2026-09-11 更新**：`z-pass` 已 fast-forward 合入 `master`，本条线工作已完成；
  后续在 `master` 上继续（历史记录保留于 `z-pass` 分支）。
- 矩阵 **111/13/0/0 双绿**（total=124）；phase-1 已关账（`2026-09-10-phase1-closeout.md`）。
- 主线交接见 `2026-09-10-handoff-evening.md`；本条线交接即本文件。
- 记档位置：`docs/sessions/2026-09-07-zlower-code-review.md §13.27`（语言清零专项）；
  复核结清见本文件 §5（2026-09-11）。

## 8. 收尾补记（2026-09-10 晚，公司会话）

- **batch 3 漏网 25 行**：4 arch CodeGen 桩注释＋aarch64 Select（`z-pass：标记由 pass 展开…`）＋
  `zig_llvm.cpp:77`＋`CMakeLists.txt` 版本策略 17 行＋`build.zig:280`＋`std.zig:108` doc 注释，
  已意译收齐（源文件新增行 ≤110 列，cmake/cpp 折行）。
- **口径澄清**：`lib/std/Uri.zig`（見.香港）、`lib/std/unicode.zig`（東京市）、
  `doc/langref/test_slices.zig`（世界）是非英文**上游测试数据**，改动等于污染上游向量，
  永不触碰；`ref/zig-history/*` 为上游快照原文，同理。
- **政策决议（用户定）**：`ref/` 与 `docs/` 同等豁免——`ref/llvm/proto/*`（我们自己的 LLVM
  原型中文笔记，205 行）**不翻译**，就地保留。
- 全仓终态：`docs/`＋根 README＋`ref/` 之外零非 ASCII（`rg '[^\x00-\x7F]'` 为空）。
