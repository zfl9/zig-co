# z-dialect 待办（open issues）

> 本文件只放**当前 open** 的事项：症状、机理、修法、验收、回归钉。
> 已关闭的判词与“不做”的裁定在 `closed-issues.md`；语义权威是 `z-spec.md`；纪律与命名在
> `conventions.md`；失败与诊断在 `failure-handling.md`。
>
> **过程与旧读数不在这里**：要查某次改动或某条旧水线，用
> `git log -p -- docs/open-issues.md docs/zpass-open-issues.md`（两个路径都给，才覆盖改名前后），
> 单条用 `git log -S '<fingerprint>'` 反查。
>
> **总纲（最小惊讶，用户复述）**：普通 `fn` 直接改成 `zfn`、加 `@yield` 或 `zcall` 就应该能编译、
> 能跑对。凡本文件或别处出现“只准入 X”的记述，一律读作 **NYI（暂未实现）**，而不是设计边界；
> 经用户决策的语义性拒绝只有 spec 的窄拒绝清单（defer/errdefer 内挂起、comptime 内原语、递归）。
> **类型合法性拒绝不列该清单**：结果位置与任务字段要求“能持有值”（`comptime-only`、无值类型如
> `noreturn`／`error{}`），任务头保留字段禁写，都是声明处的良构条件，不是被禁的构造；判据见
> `z-spec.md` §1、§5.2。

## 1. 当前 open 条目

### `SuspensionGraph` 没有单测（open，测试缺口）

**分类**：测试覆盖缺口，不是已知缺陷。

**症状**：五个放置站点收敛到 `separation` 一个判定、`LocalPromotionReason` 从六条降到五条、
`live-across-suspend` 只在“发射序看不出的那一种”上打，但单测数前后都是 76/76，`SuspensionGraph`
一行单测也没有。

**机理**：`separation`/`ensureScratch` 是纯切片运算（`reach`/`cut_rows` 位集 ＋ `pos_of` 一张
`InstTable`），设计档里那四条实现期修正正是“边界形状”：绕回定义的路径剪枝、种子不落在 def 上、
cleanup 体不可达时按发射序、`witness >= use` 判回边。语料只能通过 `alloc-placement` /
`spills-placement` 的计数间接观察；把剪枝写成“def 在 loop 里才剪”会让 `switch_dispatch` 形状
静默丢精度而全绿。相比之下 `brNamesContainer` 这种小得多的规则已经有单测。

**修法**：手搓 `SuspensionGraph`（字段都是普通切片）＋一个只填 `pos_of` 与 `suspend_points` 的
`OrderWalk` 桩，为四条修正各写一条 `test`；`ensureScratch` 不需要 `Sema`。

**验收**：`./work/run-unit.sh` 单测数上升且新例全绿；不放宽任何既有语料或门。

**回归钉**：四条新 `test` 块本身；门 `live-across-suspend-reach`、`local-address-reach` 的计数不变。

§2–§3 是留空的旧编号（每一项的判词都在 `closed-issues.md`），§4／§5 的引用因此不漂移。

## 4. 复现命令

```bash
./work/run-tests.sh            # 正向全量（研发期用关键词过滤）
./work/run-reject.sh           # 拒绝全量（只跑这一套语料）
./work/gates.sh                # 结构门全跑（guard 覆盖、借用审计、锁步门…；需先有 reject transcript）
./work/gates.sh --only a,b     # 迭代期只跑点名的门（与全量同一命令行、同一缓存角色与证据位置；
                               #   全量留在收口，且抽样要能看见改动面）
./work/run-probe.sh            # 探针矩阵（triage，绿即毕业）
./work/run-bug.sh              # 缺陷池（语料在 tests-bug/）
```

崩溃签名速查（当前应无输出）：

```bash
d=$(ls -td work/log/run-tests-* | head -1)
grep -m1 -oE 'z_lowering\.zig:[0-9]+|InternPool\.zig:[0-9]+|Sema\.zig:[0-9]+' "$d"/t_*.log
```

**优化面取证**（属性、循环结构、内联、跨调用转发；**不能用 `--verbose-llvm-ir`**，它是未优化 IR）：
```bash
# 优化后的模块（读数用这个）
./zig build-exe -fllvm -OReleaseFast -femit-llvm-ir=<out.ll> <case.zig>
# natural loop 读数（`print<loops>` 只打印，`-disable-output` 不落盘）
opt -passes='print<loops>' -disable-output <out.ll>
# 隔离的 LLVM 实验：手改“未优化 IR”的副本后重跑 O3，两边都过 opt，差异只能来自手改
./zig build-exe -fllvm -OReleaseFast --verbose-llvm-ir=<pre.ll> <case.zig>
cp <pre.ll> <variant.ll>                       # 手改 variant：例如给 hidden params 加 noalias
opt -passes='default<O3>' -S <pre.ll> -o <base-opt.ll>
opt -passes='default<O3>' -S <variant.ll> -o <variant-opt.ll>
```

`opt` 是系统 LLVM（本仓不附带，与 stage3 同一代：`opt-20`），只用于对**手改的** IR 做隔离实验；
它不是编译路径（“拿系统工具试一下 fork 源码”不成立，那必须走 `./work/build.sh`）。

**语料级 CFG 读数**（循环形状普查）：

```bash
ZIG_CO_IR=pre ./work/run-tests.sh            # 每例的 pass 产物落运行目录（约 8 GB，随目录剪）
python3 work/tools/instruments/loop-census.py  # print<cycles> + print<loops> 逐 zfn 分类，-jN 改并发
```

`ZIG_CO_IR=opt` 留的是**矩阵自己那个优化级**的流水线之后，而矩阵编 Debug ⇒ 它与 `pre` 同形。
要读“优化后还剩什么”必须点名优化级，并把 pre 的 lost 逐个跟过去：

```bash
ZIG_CO_ZFLAGS='-OReleaseFast' ZIG_CO_IR=opt ./work/run-tests.sh <关键词...>
python3 work/tools/instruments/loop-census.py --lost-from <pre 运行目录> <opt 运行目录>
```

pre 的 lost 只有一部分是真损失：每轮都挂起的循环在 pre-IR 里有环（子调用的返回边），内联后没有。
判词与读数在 `closed-issues.md` 的「含挂起点的 zfn 循环改单入口」。

测量形状照针形存档：`tests/zcall-noinline-frame-local.zig`（未内联 `zcall` 前后的帧槽 store/reload）、
`tests/frame-addr-taken-cross-suspend.zig`（地址发布四形状）、`tests/zcall-result-placement.zig`
（结果投递三个 placement）。

## 5. 当前水线（唯一基准）

指纹 `9637bcde7f572598e56346804195e4d8ea7e765def1ba28ab4d62a42fa3ef38d`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证：**BUILD OK**；新增用例 `./work/run-tests.sh task-entry-read` **1/1 PASS**。
父内容指纹 `514055ad80b07c7708b2baa1cf1d06f52b7e9317cc21c70d07785702d3add949` 与本指纹只差
`lib/std/ztask.zig` 的注释，按用户裁定不为注释复跑全量。该父内容上的全量读数：Debug **663/663 PASS**；
ReleaseSafe **663/663**；ReleaseFast **662/663**（唯一 `resume-after-done-panics` 是 safety-only 用例）；
`./work/run-unit.sh` **76/76**；`./work/run-reject.sh` **98/98 REJECT**；`./work/gates.sh`
**40/40 pass / 0 red / 0 skip**。`-OReleaseSmall` 未复跑。

语料 **664 例**（含 `task-entry-read`）、reject **98 例**。放置门 `local-address-reach` 与
`live-across-suspend-reach` 全绿，说明本轮改动没有改变放置判定；帧字节与循环普查未在本指纹复跑，
不把旧指纹的读数当作本水线的一部分。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
