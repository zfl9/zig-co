# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

（无。）

## 2. 当前水线（唯一基准）

指纹 `abd65470c59ccbda5eb85a3d0ee025c22620eeb2a500128e5383efc27f8bffdf`
（`build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本水线（2026-12-07 收口，`std.co`／`+co` 命名契约落地后的完整读数）：全部读数在本指纹上取得。
当前树的指纹以 `build/stage3/.source-stamp` 为准（`docs/`、`tests/`、`work/` 不在指纹范围内；
任何 `src/`、`lib/std/` 编辑都会前进它）。

- `./work/build.sh` **BUILD OK**（增量，stage3 Debug；编译前 `gates.sh --preflight` 24/24）。
- Debug 批量口径：全量 `./work/run-tests.sh` **813/813 PASS**；
  `./work/run-reject.sh` **147/147 REJECT**；`./work/run-unit.sh` **151/151 PASS**。
- 结构门：`./work/gates.sh` **pass=60 red=0 skip=0**。门集合是 `./work/gates.sh --list` 的声明顺序；
  `branch-hints` 与 `zfn-debug-info`（pre-opt IR 上的两道钉子）现在是默认成员。
- 门牙齿：`./work/gates/sweep.sh` **pass=189 fail=0 skip=0**。
- 形状矩阵：`./work/run-shape.sh` **156/156 PASS**。
- 发布档全量：`-OReleaseFast` **812/812 PASS**、`-OReleaseSmall` **812/812 PASS**，`timeout=0`；
  safety-only 的 `resume-after-done-panics` 按 `// mode-scope: safety-only` 整例移出 plan（plan 头行
  与矩阵日志都列出该排除）；per-unit 编译预算按优化档推导（Debug 60 s，三档 Release 120 s）。
- 未在本指纹复跑的面：`probe-zfn-debug.sh`（需要 gdb 的端到端探针）、帧字节与放置仪器
  （`frame-bytes.py` 等；最近一次读数在指纹 `36f10d75`，口径见 `perf-baseline.md` §2.62）、
  以及按需的 `check-c-opt-flags.sh`（上游合并后跑）。本主题不改变帧版式与放置计数。

适用范围：全部读数在本指纹上测得；未跑的模式不隐含通过。内存与墙钟读数跨机不可比。
