# 交接（2026-09-08 晚，公司场 → 家，HEAD=`71d6e452` 起）

## 基线（本场结束）
- **矩阵 91/29/0/0 total=120**（`run-probe-0908-182539.log`，含 linker B 步）。
- stage3：`0.15.2+ztask.71d6e4522`（llvm_only，81MB，`./zig` symlink 即它）。
- master 冻 `fc300ecc`；z-pass 推至 `71d6e452`（本场 13 连 commit，见下）。
- 工作区交接后干净（另一侧文本随本场一并入库，见 §另一侧）。

## 本场 commit 链（z-pass，老 → 新）
| hash | 内容 |
|---|---|
| `71a928d0` | P3：`z_br`/`z_condbr` 新原语（14 文件，零行为） |
| `b657609c` | P4-station-0：leaf R 臂 exit→z_br（airZBr 活体） |
| `75cdb6e2` | P4-station-1：loop 站 yielded 判→z_condbr＋DONE 尾→br |
| `91c3f9bb` | P4-station-2a：leaf 残留 DONE→z_br |
| `fb69f333` | P4-station-2b：comp D-inner→condbr＋4 静态尾→br |
| `8878aea2` | P4-station-2c：comp select 清零（合成 select 零残留） |
| `b6c928fe` | P5：注释扫雷＋appendZIndirectBr 铁律制度化 |
| `b6a54e3d` | 正名旧脊柱→主脊柱＋ledger #2 更正（#1 已结 `c83ae8bb`，误删） |
| `1031a68f` | plan P3-P5 回填＋死 labeladdr（3633）删除 |
| `f75fcda` | 脚本：run*.sh 汇总置尾 |
| `b377c588` | 改名 `z_blockaddr`→`z_labeladdr`（53/53 对称零行为） |
| `aec6ee5` | 记档：审计回执 |
| `71d6e452` | 小活：liveness 旧注＋注释残留＋§11 回填 |
| （本场剩） | linker B：main.zig `-fno-lld` 静默忽略（已 build＋矩阵绿，待入库） |

收官态：indirectbr 仅剩 leaf:1289／comp:3439 真 entry 派发；`z_labeladdr` 仅存 pc
算术＋dispatch 基址；drive/spawn 门卫为 Sema 原生 cond_br（保留）。

## 另一侧输入状态（本场并行写入，已原样入库，未改一字）
- **改名提议** ✅ 已执行（`b377c588`）。
- **审计① R-head 重派生** → phase-2（已接受，plan 有案）。
- **审计② 死 blockaddr** ✅ 已清（`1031a68f`）。
- **注释卫生 ~8 处** ✅ 已清（`71d6e452`，:6-7/:1798 保留，其余机制语言化；
  总验收提的 ~5 处 blockaddr 旧名同批刷掉）。
- **§11 回填** ✅ 已补（P4/P5/改名，我侧部分）。
- **§12 linker**：A ✅ 坐实（`ld.lld … -o` 在分探针 c.log，矩阵尾看不见）；
  B ✅ 落地待入库（本场）；C（dev 开关 ~15 行）**未开**；conventions 瘦身铁律已收录。
- **总验收结论**：机制层＋跳转层收官；值复用层剩 R-head（phase-2）。

## 未开线程（按推荐序）
1. **linker C**（dev.zig linker 开关 6 行＋Config 强制 use_lld 5 行＋main 忽略 4 行；
   MachO 按 §12.6 保留；落地验 `nm`／体积）。与 P4 正交。
2. **P4 功能线**：whiletrue-min、P4-2/3/4、prev-seg 根治 → 关账 104/13 → Release 全量。
3. **phase-2**：R-head prologue 值复用；编译期实测；`@ptrCast` 收敛。
4. **拆分（§2-#3）**：决议延后（P4 关账后），量体已记 plan。
5. **决策项**：§12 macOS 长期路线（保留 MachO 现状即可，不急）。

## 回家续跑手册
- `git pull`（z-pass）；`./zig version` 应为 `0.15.2+ztask.71d6e4522`（或更新）。
- 改完码：`git diff` 自审 → `./zig ast-check <file>` → `./work/build-fast.sh | tail -n4`
  → `./work/run-probe.sh | tail -n3`（build/run 分开调用；汇总已置尾）。
- 取证一律经脚本：`ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-probe.sh <keyword>`；
  **禁直调 `zig build-exe`**（纪律）；分探针 c.log 在 `work/run/probe/zprobe_*/`。
- 纪律档：`docs/agent-discipline.md`；设计图：`2026-09-08-zpass-native-goto-plan.md`；
  总账：`2026-09-08-zpass-deliveness-ledger.md`。
- work/tmp 已空；另一侧若继续写 review.md，用“备份→只加我侧→恢复”法提交（见本场记录）。
