# 2026-09-19 通宵：dogfood（真实形状程序）与两项发现

> 性质：**证据补齐 + 发现记录** ✓。背景 ✓：出厂判据“零拒绝”目前只是**语料测得** ✗
> （485 例 + 156 形状 ✓），对“任意合法程序”无证明 ✗ ⇒ 本轮按 `docs/zpass-roadmap.md` §17.5 的建议，
> 用 z 写一个**不带语料视角**的真实小程序 ✓，专抓语料外的形状 ✗。

---

## 1. 程序 ✓ `tests/dogfood-task-pool-deadline.zig`

形状（都是真实程序里会写的 ✓）：**主管 + 三个服务时长不同的 worker + 逐轮轮询 + 截止期批量取消 + 逐步累计**。

* `step(units)`：leaf，`while` 里 `@yield()` `units` 次，返回 `units` ✓；
* `worker(units)`：`while` 两轮，每轮 `const done = z_call step(units); total += done;` ✓
  ⇒ **结果在同一个 run 内被消费** ✓（= 投递阶梯的**第二档形状** ✓）；
* 主管：`@spawn` 三个 worker（`units` = 2 / 5 / 7 ✓）、每轮对 `.yielded` 者 `@resume` ✓、
  第 6 轮对未结束者 `@cancel` ✓；终局断言 = `fast.state.done == 4` ✓、两个被取消者 `.canceled` ✓、
  共享计数 `g_finished == 1` ✓、`g_units == 4` ✓ —— **取消者一个字都没写进共享状态** ✓。

⇒ **编译、运行、全部语义断言通过** ✓（`pass=1` ✓）。同时说明：这个形状在**现有实现**下无需改任何东西就能工作 ✓。

## 2. 发现 ①（**真发现** ✓）：取消的**生效延迟**与“取消时任务停在哪个站点”有关 ✗

* 现象 ✓（首轮运行、逐轮打印状态与进度）：第 6 轮同时取消两个 worker 时 ——
  `slow`（正处在**它本轮的第一个** `z_call` 内 ✓）**当轮**即收敛为 `.canceled` ✓；
  `steady`（正处在**第二个** `z_call` 内 ✓）连续 **3 轮** resume 后仍是 `.yielded` ✗ ⇒ 第 9 轮才收敛；
* **最小复现探针** ✓（`tests-probe/cancel-second-call.zig` ✓，用完已撤 ✓）：
  同一 `leaf` ✓，一个任务在“唯一那次 `z_call`”内被取消 ✓、另一个在“第二次 `z_call`”内被取消 ✓
  ⇒ **两者都是“取消后再 2 次驱动”才收敛** ✓ ⇒ **“第一个/第二个 z_call 之别”被否证** ✗；
  但**都**不是“当轮生效” ✓ ⇒ 延迟是**站点相关** ✓ 而非任务相关 ✓。
* **定性** ✓：这是**延迟**差异 ✗，**不是**语义错误 ✓ —— 终态正确 ✓（`.canceled` ✓）、
  无错误值 ✓（取消者的累计为 0 ✓）、未写共享状态 ✓、`fast` 正常完成且结果正确 ✓。
* **与既有口径的关系** ✓：spec 未承诺取消的**驱动次数**（只承诺终态与“协作式” ✓）；台账已知
  “`.canceled` 只在某站点的 done-road 关卡被切断” ✓ ⇒ 延迟取决于“离下一个站点还有多远” ✓ 是**可解释的** ✓。
* **处置** ✓：dogfood 用例**钉语义 + 延迟上界** ✓（`round <= 截止轮 + 3` ✓，注释写明观察区间 ✓），
  并在台账立一条**观察项** ✓（不是 bug ✓，暂不需拍板 ✓；若将来要做“取消立即生效”的保证 ✓，那时再定 ✓）。

## 3. 发现 ②（**方法论** ✓）：轮数模型容易算错 ✗

我第一版把“fast 收敛轮数”算成 5 ✗，实测 **4** ✓（`@spawn` 的那次驱动 + 每轮一次 `@resume` ⇒
4 个 `@yield` + 返回共 5 次驱动 ⇒ 第 4 轮结束时就已 `.done` ✓）。**教训** ✓：驱动次数这类
“行为钉子”必须**先测再写** ✓（与 `net-timeout-cancel` 之类既有用例的写法一致 ✓），
不要靠心算 ✗。

## 3.5 发现 ③④（**两条陈旧注释被实测推翻** ✗✓，各转正一个钉子 ✓）

* **③ `z_call` 实参不必是“简单表达式”** ✗：`tests/net-timeout-cancel.zig` 原注释说“a z_call argument must be a simple expression” ✗
  —— 实测（探针 ✓，已转正）：二元表达式 ✓、嵌套**普通函数**调用 ✓、先绑定的局部 ✓ **三种都通过** ✓
  （`caller(2)` 返回 3+4+6 = **13** ✓）。⇒ 新钉子 `tests/zcall-arg-shapes.zig` ✓ + 旧注释已改 ✓。
* **④ 任务句柄可以放数组，**动态下标也行** ✓**：多处 net 用例的 NOTE 说“array-stored handles do not lower yet” ✗
  —— 实测：`handles[i].state` + `@resume(handles[i], …)`（`i` 是**循环变量** ✓）**PASS** ✓（total = 1+2 = **3** ✓）。
  （常量下标本就由 `tests/resume-task-in-array.zig` 钉着 ✓。）⇒ 新钉子 `tests/task-array-dynamic-index.zig` ✓ +
  四处旧 NOTE 已改正 ✓（net-timeout-cancel / net-epoll-basic / net-fan-in / net-graceful-shutdown ✓ + 本档 dogfood ✓）。
* **教训** ✓（与 §3 同源）：**注释不是事实** ✗ —— 两条都会让使用者白白绕路 ✗；凡写进用户向文档的限制
  必须先有钉子 ✓（`docs/z-guide.md` 的每条限制都已注明对应用例 ✓）。

## 4. 本轮连带 ✓

* `tests-probe/` 用完即空 ✓（回到只剩 `README.md` ✓）；
* 水线 ✓：dogfood 单例 `pass=1` ✓；其余见 `docs/sessions/2026-09-19-overnight-delivery-census.md` §7 ✓
  （同轮全量 485/485 ✓、矩阵 156/156 ✓）。
