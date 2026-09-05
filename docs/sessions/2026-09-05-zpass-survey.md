# z-pass 边界普查矩阵（step-0 输出，2026-09-05）

> 目的：deny-list 藏身处地图＋keep-body/step-1 验收输入。基线 37/10/0/0 保持；
> bnd-* 22 探针（6 PASS＋16 REJECT＋0 crash），fail-loud 纪律成立（拒签全为
> `TODO (LLVM): z_* marker reached codegen (z_lower NYI)`，无错码无 crash）。
> 普查批次：`4b80c4b7`(0c-1) `6b91f020`(0c-2) `c3d74928`(0c-3)。

## 1. 现状 PASS（keep-body 不得 regress＝回归锚点）

| 探针 | 形状 | 结论 |
|---|---|---|
| bnd-defer-plain | defer(纯清理)+z_call | PASS（1/10001） |
| bnd-discard | 非void z_call丢弃 | PASS（21；无use仍合成drive→只为挂起也切） |
| bnd-struct-cross | const struct跨段读 | PASS（7；不触发值边） |
| bnd-multi-spawn | 同fn双task交织 | PASS（111/211；无干扰） |
| bnd-comptime-block | comptime块＋z_call | PASS（14；零残留） |
| bnd-errdefer-plain | errdefer在场不触发 | PASS（g==1未误跑） |

## 2. 现状干净 REJECT（keep-body 逐个收复＝验收清单）

| 探针 | 形状 | 拒点 | keep-body 考场 |
|---|---|---|---|
| bnd-if-yield | if两臂z_call | cond_br整函数TODO | split主战场 |
| bnd-loop-yield | while＋var计数 | loop/alloc TODO | split＋promotion |
| bnd-for-yield | for迭代＋累加 | loop TODO | 同上 |
| bnd-switch-yield | switch各臂z_call | switch_br TODO | split |
| bnd-try-yield | try/catch＋z_call | try_cold TODO | 错误传播恢复 |
| bnd-early-ret | suspend前早退 | cond_br TODO | ret改写（含999路） |
| bnd-nested-block | label块＋break带值 | z_resume形TODO(20:5) | split须认此形 |
| bnd-addr-local | &var跨段读写 | alloc/ptr TODO | promotion活例（→16） |
| bnd-slice-derive | 局部数组派生slice | 聚合TODO | promotion（→14） |
| bnd-zcall-in-cond | z_call作if条件 | cond_br TODO | consumer搬家 |
| bnd-while-cond | z_call作while条件 | loop/cond TODO | 同上（→30） |
| bnd-while-capture | while-let捕获＋变异 | loop TODO | 同上（→140） |
| bnd-event-loop | while(true)+switch(@yield()) | 三重TODO | 终极验收锚点（→12） |
| bnd-panic-parity | @panic | unreach TODO | 只钉响亮拒绝（届时转退出码harness） |
| bnd-errunion-ret | error-union返回 | z_call TODO（Sema已通！） | ret改写done路 |
| bnd-task-canceling | @task跨块读 | z_task TODO | R头物化覆盖 |

## 3. 关键发现（step-1 输入）

1. **Sema层已无阻**：error-union z_fn一次通过；全部16拒点皆在pass（整函数TODO），
   Sema→pass职责切分干净，keep-body只需动`z_lower.zig`。
2. **discard推论**：split触发条件＝"存在suspend点"，不依赖"use存在"。
3. **@task推论**：作R头物化def走spill统一规则（§2 §4末条已覆盖）。
4. **窄拒绝清单不变**：defer/errdefer体内suspend、comptime内标记、递归（§2 §6）。
5. **门卫重drive**：已人工验证（Debug panic／ReleaseFast静默），本次未立探针
   （panic不可RUN=PASS；立探针待退出码harness，见bnd-panic-parity头注）。
6. **组合矩阵轴**（step-1验收用）：循环×分支×def/use位置（§2 §4两反例形状全覆盖：
   bnd-loop-yield＝store@D考场，bnd-while-capture＝稳态重算考场）×取址位置×派生形状。

## 4. 状态

step-0 关闭。下一步 step-1（split-in-place＋spill数据流），验收＝本表§2全翻PASS＋§1零regress。
