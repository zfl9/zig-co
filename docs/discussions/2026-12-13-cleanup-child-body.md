# cleanup body 普通 child body 化

> 用户裁定（2026-12-12）：取消臂 / cleanup body 按普通 child body 建模，只保留 cancel arm 的真实
> 发射与接线审计。AstGen 的站点 payload 关联在本轮之前已落地；本记录只记 lowering 的模型化。

## 1. 当前形状

- `TagSets.body_host = body_container ∪ {z_call}`。`body_container` 仍只含带普通 join 的容器，
  join 分配与 source-control 审计读它；body 走查、`InstLoc`、`EmissionOrder`、`Emitter` 的 body
  下降读 `body_host`。`z_call` 仍留在 `suspend_point` 与 `non_register`。
- `InstView.childBodies` 直接解码 `z_call` 的 `ZCall.cleanup_off/len`：空范围返回 `none`，坏窗口
  返回 `malformed`，与其它固定 body host 共用同一套软解码与 `air_table_cleanup` 审计。旧的
  `zCallCleanup` 软解码入口已删除。
- `BodyTree.walkBody` 在正常 walk 中把 cleanup 登记为 `cleanup_body` child；`cleanup_sites`、
  post-walk 补扫与 `cleanupBodyOf` 的独立站点路径已删除。子 body 编号仍是 parent-first，cleanup
  的 id 现在紧跟它的站点，不再排在整个入口可达 body 之后。
- `InstLoc.singleBodyWindow` 把 `z_call` 与 block/loop/inline 并列：读 cleanup 走 `ZCall.cleanup`，
  写回走 `InstWriter.setZCallCleanup`。两个 locator 不再有 `z_call` 分支，`bodyContaining`/
  `writeBodyAt` 也没有 cleanup 专用臂。
- `EmissionOrder.recordBody` 把 `z_call` 记为挂起点后立即递归 cleanup child；发射序是“站点、
  cleanup 子树、站点所在 body 的下一成员”。`cleanupOwner`、`cleanupSite`、`sameCleanupDomain`
  与 build 的 cleanup 补扫已删除。
- `SuspensionGraph` 给 `z_call` 增加 `z_call -> cleanup entry` 的 cancel edge。`resume_of` 仍只指
  站点完成后的 continuation；cleanup 的 fall-through 仍是 `no_node`，没有普通 join。
- `Emitter.emitCancelGuard` 只负责 cancel flag load、`.cold` 分支与目标 label 检查；cleanup 的
  `emitBody` 铺下移到 `emitZCall`，在站点调用之后、站点 join label 之前铺下，cleanup 体自身以
  共享 done label 结束。guard 保留时 cancel prong 转向 cleanup label；guard 省略（cleanup 只含
  无运行期记录）时 cleanup 仍铺成不可达终止块并被计数。输出顺序不变，`cleanup_bodies_emitted`
  与 `Session.verify` 的 tabled/emitted 计数保留。
- `SlotLoads` 不再按 cleanup 域拆 reader：`CleanupProof`、`partitionReaders`、
  `cleanupGroupFor`、`appendCleanupGroup`、`cleanupEntryAdmissible`、`cleanupBodyRepeats`、
  `CleanupLoadSummary`、`LoadAnchor.cleanup_entry` 与 `LoadAnchorKind.cleanup_entry` 均删除。
  cleanup reader 与普通 reader 走同一套 `groupByBody` / `preheaderFor` / 三个 merge。
- `BodyPrologue` 删除 `availability.at_cleanup`、alloc forwarding/preheader 对 cleanup body 的
  提前拒绝，以及参数来源的 cleanup 行；`dropCleanupRecord` 仍按 body 祖先链识别 cleanup 子树，
  只影响 `cleanup-clone` 的 debug 记录，不参与 load/order/guard。

## 2. 关键取舍

### 2.1 cancel edge 是“远侧边”，不是第二个 resume

`resume_of` 是 zcall 结果首次可用的位置（站点完成后的 continuation），但 `fillCutRows` 与
`closeResumeReachable` 不能只从 `resume_of` 播种。cancel arm 是站点的另一条远侧边：值在站点
之前定义、在 cleanup 内读取时，它同样跨过了站点这次挂起。只播种 `resume_of` 会让
`anchorReachesInSegment` 把这种 reader 判成同段，随后 load 被提到 cancel drive 不执行的位置；
`cancel-cleanup-resume` 的 spill slot pointer 就是这样在 verify 阶段暴露的。

因此两处都改为遍历挂起点的**全部 successor**：`fillCutRows` 在每个 successor 上置该挂起点的 bit，
`closeResumeReachable` 从每个 successor 起做可达闭包。`resume_of`、`is_continuation` 与 drive-root
语义不变；只有“远侧”这个集合从 continuation 扩成 successor 集合。这样 cleanup reader 与普通
reader 用同一条 crossing 规则，不需要任何 cleanup 专用 proof。

### 2.2 load 数量变化是预期内的

cleanup 成为普通 child 后，它的 reader 进入普通分支合并判据。分支合并仍要求
`groupsReadTwice`（某条路径读到两个组的 reader），所以 cleanup 内互斥的两臂不再被“cleanup entry
一条 load”强行合并：每臂各一条，`readers == loads`。有 entry load 的参数/单写点来源仍可被 entry
fallback 吸收成一条，此时 cleanup reader 复用 entry load。

本轮的锁定用例与测量值（事件 `readers/loads`，均为 `body_id=0`，不再有 cleanup 行）：

| pin | 旧 | 现 |
|---|---|---|
| `zfn-param-cleanup-outside` | `(3,2)`：普通 1 + cleanup 1 | `(3,3) def_reader` |
| `zfn-param-cleanup-loop` | cleanup entry 复用 | `(2,1) entry anchor-crosses-suspend` |
| `zfn-param-cleanup-inner-loop` | `cleanup_entry (1,1)` | `(3,3) def_reader` |
| `zfn-param-cleanup-multi-root` | cleanup entry 复用 | `(5,1) entry anchor-crosses-suspend` |
| `zfn-param-cleanup-two-params` | 每参数 `(2,2)` cleanup 行 | 每参数 `(2,2) def_reader` |
| `zfn-param-cleanup-conditional` | 每参数 `(2,2)` cleanup 行 | 每参数 `(2,2) def_reader` |
| `zfn-param-cleanup-two-reads` | `(4,2) body_first` | `(4,2) body_first` |
| `cancel-cleanup-spill-arm-reads` | `(4,3)` | `(4,4)` |
| `cancel-cleanup-call-result-arm-reads` | `(4,3)` | `(4,4)` |
| `cancel-cleanup-call-result-inner-loop` | cleanup entry `(2,1)` | `(2,2) cycle_container`，cleanup 内环的 preheader |
| `cancel-cleanup-block-param-two-reads` | cleanup entry 1 + 普通 2 | `(4,4) def_reader` |

`zfn-param-cleanup-two-reads` 仍由同 block 的两条 reader 共享 `body_first`；`cancel-cleanup-block-param-inner-delivery` 的 cleanups 内投递仍按 body 分组，`(2,2)`。这些变化是普通规则的直接结果；
gate 按 `def_reader`/`body_first`/`cycle_container`/`entry` 更新，不恢复 cleanup 专用 proof。

### 2.3 不是所有“靠前”的 anchor 都能服务 cleanup

`anchorDominatesReader` 的祖先分支只说明 anchor 在 reader 之前发射；对普通 fall-through child 这是
支配，对 cancel arm 还要经过站点的挂起。普通规则由 `anchorReachesInSegment` 回答：站点 bit 已在
`fillCutRows` 的全部 successor 上播种，所以站点之前的 anchor 到 cleanup reader 一定被判 crossing。
不再需要 `sameCleanupDomain`，也不再需要按 cleanup 域把 reader 拆开。

### 2.4 仍然必需的 cleanup 代码

- `BodyKind.cleanup_body`、`bodyRefById`/`childBodyId` 与 `z_call` 的 body slot：表示一个 body。
- `Emitter.emitCancelGuard` 的 cancel flag load、`.cold` 分支与 `emitZCall` 的 cleanup 铺下；
  `cleanup_bodies_emitted` / `Session.verify` 的接线审计。
- `SuspensionGraph` 的 `z_call -> cleanup entry` cancel edge 与 cleanup terminal fall-through。
- `CallSites.cancel_guard_elided` / `collectCallTails`：cleanup child 含运行期指令时保留
  guard；只含无运行期记录的 cleanup 不 veto，站点仍可省 guard（cleanup 体仍作为不可达终止块铺下）。
- `BodyPrologue.dropCleanupRecord` 的 `cleanup-clone` 策略：只丢 cleanup 副本的 debug 记录，
  不泛化到所有 cloned body，也不影响 load/order。

## 3. 验证

- `tests/cancel-cleanup-*`、`tests/cancel-*`、`tests/defer-zcall-result.zig`、`tests/zfor-cancel-cleanup.zig`、
  `tests/zcall-field-cancel-cleanup.zig`、`tests/zcall-tail-cancel-cleanup.zig`、
  `tests/cancel-cleanup-reads-result-location.zig` 全绿；后者仍锁定 forwarded=6、computed=调用前值。
- 全量 Debug：`run-tests` 822/822、`run-reject` 148/148、`run-unit` 157/157、`gates` 61/61（最终测量值见
  `open-issues.md` §2 与提交信息）。
- `check-body-container-lockstep` 的四端改为 `body_host`；`check-walk-lockstep` 的 body 集合改为
  `body_host` 并单独锁定 `z_call` cleanup 的 walk/emission；`check-tag-placement` 继续把 `z_call` 当
  non-register；`check-suspension-graph-arms` 仍把 `z_call` 当 suspend point。
