# 2026-10-27 傍晚：FrameLayout 文档漂移（只读 review 记录）

> 性质：只读核对后的发现记录，**未改代码、未改活文档**。按 `docs/README.md` 的收纳规则放
> `sessions/`，作为家端处理清单；结论以记录时工作树为准。
>
> 记录时 HEAD：`223715db566e1d3ad91111eddef67c2eecb1b310`。`work/zig-src/src/z_lower.zig` 与 HEAD
> 一致；`docs/zpass-final.md` 工作树另有未提交改动，但本档引用的 192–196 行与 HEAD 内容相同。
> 工作树里其他未提交路径属于别的会话，本档未触碰。

## 背景：当前帧版式核对结论

用户核对的目标形状是：

```zig
pc: u8~32,
params: struct { ... },
locals: struct { ... },
spills: struct { ... },
child: union { ... }?,
```

核对结果：**分组语义对，表示层不是嵌套 struct/union**。

- `FrameLayout` 是 builder：记录组边界（`pc_end` / `param_count` / `local_start` / `spill_start` /
  `child_start` / `has_*`），最后由 `tupleType` 生成**一根扁平 tuple**。
- 每个 param / local / spill 都是 tuple 的独立匿名字段；`params` 不是子结构，参数 i 的 field 为
  `1 + i`（`z_frame_field_param_base = 1`）。
- `pc` 是 field 0，按 `plan.sites.items.len` 选 `u8` / `u16` / `u32`（`pcSlotType`，
  `work/zig-src/src/z_lower.zig:1028`）。
- `locals` / `spills` 按需出现；没有槽时整组缺席，不是空结构。
- `child` 不是 tagged union：最多一个字段，类型取所有子帧中 `abiSize` 最大者，等大保留先者；
  槽对齐另行取所有子帧对齐的 max；站点处 bitcast 到各自 callee 帧类型
  （`work/zig-src/src/z_lower.zig:9646`、`:9651`、`:7760`）。
- leaf 没有 `z_call` station，所以不调用 `appendChild`，帧 tuple 里**没有** child 字段；这是“整组
  缺席”，不是 optional/空槽。注意 lowering 已没有 leaf/compositor 分支，实际判据是“计划里有没有
  `z_call` station”。

## 待处理的文档漂移

### `spills` 的组注释仍写“条件站结果”

位置：

- `work/zig-src/src/z_lower.zig:1036`：`spills (cond-station result, val-spills, loop crossings)`
- `docs/zpass-final.md:193`：`spills, // 溢出槽（条件站结果、值溢出、环回跨越；组秩在 locals 之后）`

现行代码：

- station 结果槽走 `appendLocal`（`Layout.init`，`work/zig-src/src/z_lower.zig:9805`），属于 `locals`
  组，不在 `spills`。
- `spillAnalyze` 只收 `registerValue` 定义（`:6449`）；`z_call` 在 `non_register_tags` 里
  （`:5848`），不会进 spills。
- local 槽的普查口径也把 station 结果算在 locals 的五个来源里
  （`reportTierCensus`，`:9982`）。

处理方向：把 `spills` 的描述收窄为“值溢出 / 环回跨越”等 `registerValue` def；station 结果槽的描述
移到 `locals`。但 `docs/zpass-final.md` 是 spec（最高权威），动手前应先确认是 spec 行文滞后于实现，
还是实现需要改回 spec；本记录只列事实，不替用户裁定。

### `locals` 的组注释过窄

位置：`docs/zpass-final.md:192`

```zig
locals, // 跨挂起局部变量槽（**按需提升**：只有跨挂起的 alloc 才进这里，见 §3.1）
```

现行代码的 `locals` 组有五个来源（`Layout.init`，`:9690` 起；普查同口径，`:9982`）：

1. `loop_switch` 操作数槽（`:9708`），跨回边携带；
2. 值容器 / block 结果的帧槽（`:9731`），栈层不成立时才进；
3. 失败“留栈”判据的 `alloc` 局部（`:9767`）；
4. station 结果槽（`:9805`），栈层/直接投递不成立时才进；
5. `@yield` 的 resume 值槽（`:9827`），直接读 payload 不成立时才进。

处理方向：spec 这行应改成“body 需要稳定槽位身份的局部存储”并列出上述来源，或至少不再写“只有
跨挂起的 alloc”。同样属于 spec 行文，需先裁定再改。

### `child` 的 tie 描述与实现不完全一致

位置：`docs/zpass-final.md:194-196`

```zig
child, // ... 单字段 =
       // max child frame（abiSize 最大，tie 取 abiAlign 最大），站点内 bitcast 到各自 callee
       // 帧型 ...
```

现行代码：

- `maxUnionTy`（`work/zig-src/src/z_lower.zig:1866`）只比较 `abiSize`；等大时**保留先者**，以保证
  选择与访问顺序无关。
- `childSlotSummary`（`:9651`）另外把所有候选的 `abiAlignment` 取 max 作为槽的声明对齐，所以
  “槽对齐最大”成立，但“选中的存储类型按对齐决胜”不成立。
- `appendChild`（`:1125`）断言至多一个 child 槽。

处理方向：spec 改成“存储类型按 `abiSize` 最大，等大保留先者；槽对齐取所有候选的 max”。这处与
上面 `spills`/`locals` 两处不同，代码侧没有明显疑点，主要是 spec 措辞滞后。

## 核对命令

```bash
rg -n "appendPc|appendParam|appendLocal|appendSpill|appendChild" work/zig-src/src/z_lower.zig
rg -n "fn pcSlotType|fn maxUnionTy|fn childSlotSummary|fn spillAnalyze|fn registerValue" \
    work/zig-src/src/z_lower.zig
rg -n "locals,|spills,|child," docs/zpass-final.md | head
```

## 状态与边界

- 本轮**只读**：没有改源码、没有改 spec/活文档、没有跑 build 或测试矩阵。
- 本档只记录待处理项，不代表已经裁定“应该改文档还是改实现”。
- 若家端只做注释/spec 措辞修正，按 `docs/conventions.md` 的“纯注释/单用例改动用 keyword 过滤子集”
  纪律即可；若顺手动了机制，再按全量四腿收口。
