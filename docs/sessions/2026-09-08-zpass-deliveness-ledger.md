# 去 liveness/Verify 总账（2026-09-08 晚，基线 91/29/0/0，HEAD=`854c19f0`）

## 已兑现

1. **行数**：Liveness.zig +82→+6、Verify.zig +68→+3（上游文件实质 revert）；
   entry anchor 消亡；leaf 整轮 find 扫描删。代价：P2 新机制 ~240 行
   （断言＋ZSnap 回滚）——停在此处是以 240 换 150，不赚。
2. **真 bug×2**：bly 孤儿变异（liveness-skip 掩埋）、prev-seg 错序 setup
   （Verify 只报不修）。双证伪：禁门复活→点火回滚→干净 TODO（原先崩）。
   最危险形态是静默错码（stale 但已发射的值），堵在变现前。
3. **制度**：改写前置门从纪律变机制（非成功即 restore＋drop frame 键）；
   review §8 关闭，§9.3 作废（assertions_on 常开更原生）。
4. **解锁**：D-flat mirror 约束作废，P3/P4 原生 goto 路通（liveness 下不可能做）。

## 值不值

值，前提 P3/P4 执行。去 liveness 是挖壕沟不是收庄稼；净赚在 P4
（静态跳转税，plant1b1 预计 -200~400）＋旧机删除（-1000）。

## 待收割（价值序）

1. P4 原生跳转（z_br/z_condbr 逐站迁移；LLVM 拿真实 CFG）。
2. 旧机整刀删除（§2-#1，可提前，断言兜底）。
3. 注释大扫除（三定律遗迹；appendCondBr mirror 契约重评）。
4. 断言补齐（switch 臂欠覆盖；drive/spawn 路径未保）。
5. P4 功能线（prev-seg 根治、whiletrue-min、P4-2/3/4——与重构线别混）。
6. 编译期实测（省下的时间从未量化，全量计时结账）。
7. Release 全量双跑（§10 硬门槛，P4 关账条件）。

## 取证纪律补遗

- `ZIG_CO_ZFLAGS` 只经 run-probe.sh 透传；直接调 zig 放 argv。
- 版本号不变命中 zig-cache 旧件；取证一律 `--cache-dir` 新目录。
- 并行 job 日志交错误导定罪；`--verbose-air` 崩时只吐 ubsan（正常现象）。
