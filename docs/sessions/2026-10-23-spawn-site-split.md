# `expandSpawnOne`：解码一个站点再合成它

`emitPlan` 的六刀之后，`z_lower.zig` 里最长的函数换成了 `expandSpawnOne`（480 行）。它有一个
in-code 约定却没有边界：「decode time（只读，不许 append）」与「synthesis time（append，读必须按索引
重取）」。这个约定是 `use_after_growth` 那类 bug 唯一的分界线，而当时它只存在于一段注释里 —— 新增
一次 append 就能悄悄把它打破。

两刀的处理都把这条边界变成结构，而不是注释。

## 第一刀（`906ece8b`）：`SpawnSite.decode`

| 项 | 前 | 后 |
|---|---|---|
| `expandSpawnOne` | 480 行（解码 ~170 + 合成 ~300，中间一行注释） | 306 行（纯合成） |
| 解码 | 20 多个局部 `const`，其中 3 个是持有堆分配的列表 | `SpawnSite.decode` 返回 `?SpawnSite`（138 行） |
| 失败路径 | 每处 `return spawnSkip(reason)` | 每处 `return spawnSkipSite(reason)`（同一条日志格式） |
| 列表释放 | 3 个 `defer`，散在函数头部 | `SpawnSite.deinit` |

结构要点：

1. **拒绝路径零分配。** 解码先做完所有读取与校验（25 处拒绝），最后才做三次拷贝；`errdefer` 只覆盖
   那三次拷贝的 OOM。所以「拒绝了这个站点」不需要任何清理，也不会漏释放。
2. **拷贝就是字段。** 三个 `defer deinit` 变成 `SpawnSite` 的三个列表，`expandSpawnOne` 一句
   `defer site.deinit(gpa)`；`deinit` 成了这个记录的单一所有权声明。
3. **合成半只读 `site.*`。** 41 处裸标识符改成字段访问（脚本按「代码段内出现次数」断言后执行，
   注释里的同名文字单独改写成不带旧名的话）。合成半仍按索引重取（`dataOf(sema, site.inner_idx)`），
   因为每次 `addExtra` 都可能导致 `air_extra` 重新分配。

## 第二刀（`96e6e5fa`）：`resolveChildFrameType` ＋ 一个拒绝日志

解码里唯一的嵌套控制流是子帧类型查找：`blk` 里 `defer` 放锁、`ensureFuncBodyUpToDate` 前后显式
unlock/lock，因为那次等待会重入编译并**带着已释放的锁返回**。这套协议的正确性写在 13 行注释里，
而注释粘在一个匿名的 block 上 —— 这本身就是「这块想要一个名字」的信号。

- `resolveChildFrameType(pt, callee: InternPool.Index) !?Type`：表查找（实例键与 `owner_nav` 模板键）、
  互斥协议、等待全部归它；`decode` 直读（138 行，无嵌套）。
- 三种拒绝形状共用一行日志：`spawnSkipLog` 是记录，`spawnSkip`（bool）、`spawnSkipSite`（decoded site）、
  `spawnSkipType`（frame type）是三个回答形状。`spawnSkipNull` 改名 `spawnSkipSite`（它回答的是站点，
  不是「null」）。
- `work/tools/rename-identifiers.py` 补上 `inline fn` 作为声明形式：这次改名需要的声明就在文件里，
  工具却拒了。`work/tmp/u66/` 四份夹具钉住新行为（`inline` 声明被接受；只有调用点的文件仍被拒绝）。

## 读数

| 量 | 前 | 后 |
|---|---|---|
| `expandSpawnOne` | 480 | 306 |
| `SpawnSite.decode` | — | 138 |
| `resolveChildFrameType` | —（匿名 block，~40 行含注释） | 43 |
| 全档最长函数 | `expandSpawnOne` 480 | `emitBody` 463 |

两次都是先 `./zig ast-check`、`./zig fmt --check`、`./work/build.sh --incremental`，再跑四条腿：
tests **558/558**、reject **70/70 ＋ 23 闸**（`audit done: 0 findings (67 impure scopes)`）、
unit **69/69**、probe `perf-` **8/8**。指纹 `6466f347…` → `7219b2a8…`。

## 下一刀

`emitBody`（463 行）与 `expandSpawnOne` 现在的 306 行是两个不同的问题：前者是「一个体的每个成员按
位点发射」的长 `switch`-式编排，后者是已经只有一种职责的合成流程。合成半若还要切，切点应是
「任务头 + 帧参数 + 覆盖断言」（现在约 150 行，从 `task_init_insts` 建起到
`assertPrologueSeeded` 结束），而不是再按控制流切。`emitBody` 需要先读，别按行数动。
