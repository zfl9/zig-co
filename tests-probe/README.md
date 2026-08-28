# tests-probe —— 探针暂存区（版本控制）

> 探针 = 未定性的刁钻构造式最小复现。**不转正不落账，清空是本目录的
> 常态**（当前为空）。

## 分拣流程（V73.5 定稿）

```bash
./work/run-probe.sh -j8            # 四态矩阵：PASS / REJECT / CRASH / RUNFAIL
./work/run-probe.sh -j8 keyword    # 子集（文件名子串匹配）
```

| 判定 | 含义 | 去向 |
|---|---|---|
| PASS | 编译+运行成功（断言在探针内部） | 转正 `tests/`（语义命名） |
| REJECT | 编译期优雅拒绝 | 语义正确拒绝 → `tests-fail/`（// error: 注解）；守卫过严 → 修 |
| CRASH | 编译器 panic/SIGABRT | `tests-bug/`（症状+初判注释） |
| RUNFAIL | 运行失败/超时/断言失败 | 错值或运行期崩 → `tests-bug/` |

探针模板：`const std` + z_fn（跨 @yield 的刁钻构造式）+ main 断言
（`if (got != WANT) return error.SnapshotViolation`）——PASS 即自带
转正断言。

**转正验证纪律**：纯用例增删（探针转正/入账，未改编译器代码）用
run-all 的 keyword filter 子集验证即可，勿跑全量矩阵；全量双矩阵
只留给机制改动（见 docs/conventions.md §2）。

## 历史

- V73.5 第六波 12 探针（重放重算边界测绘 + 崩点变体）：
  4 PASS 转正（atomic-store/comptime-if-expr/replay-fncall/
  add-overflow）；8 入账：
  - **重放重算实锤 ×4**：u32 算术/elem+算术/比较/移位 bin_op const
    绑定跨段全走槽引用重算（got 10/10/5/20 vs want 2/2/2/4）——
    纯 load 与 plain call 除外，边界测绘收敛到「bin_op 结果未落值
    槽」
  - **replay-load-chain**：链式引用 const（w=v*2，v 先绑定）→ 编译器
    panic（新崩点，比错值更早炸）
  - **custom-generic-method**：SYM-ZERO 最小复现（用户级泛型方法）
  - **union-param**：dead-track 参数家族 3/3 全崩（erru/optional/
    union），基础参数正常
  - **container-readonly**：容器只读也崩——值保存损坏根因判定
- V73.5 第五批 11 探针（unmanaged 容器/参数跨段/@panic/状态机/负数）：
  3 PASS 转正（panic-zfn-safe/state-machine/enum-param）；7 入账
  （neg-arith **错值家族第 2 例** 94 vs 42——bin_op const 绑定重放
  重算而非值快照，与 errset-merge 同根因；alloc-free/slice-param
  = SYM-ZERO 泛型方法家族 5-6 例；errunion-param/optional-param =
  ZFN dead-track 崩——CodeGen.zig:185565 残留插桩见证；unmanaged-
  arraylist/unmanaged-hashmap = 容器家族 3-4 例——unmanaged 也崩）；
  panic-zfn-probe 行为观测：任务内 @panic → 进程 SIGABRT 消息正常
  （符合 Zig 语义，非静默——不修）。残留无门控插桩记录：
  CodeGen.zig:185565（dead-track）+ ZigObject.zig:846（SYM-ZERO）
  集中处理时清理。
- V73.5 第四批 15 探针（迭代器状态机/sort/arena/@fieldParentPtr/
  SIMD 重排/指针↔整数/union 数组/大 union/无界指针/catch 链/errdefer）：
  9 PASS 转正（array-union/big-union/catch-chain/errdefer/
  field-parent-ptr/manyitem-ptr/ret-frame-ptr/sort-slice/
  tokenize-loop）；5 CRASH 入账（crypto-random/split-iterator/
  arena-alloc = **SYM-ZERO 复发**——泛型方法调用收集缺口，p14 同族
  第 5 例；int-ptr-roundtrip = 守卫报错路径自崩 zSnapshotViolationFail
  Sema.zig:5556；shuffle-splat = zirShuffle resolveType poison unwrap
  Sema.zig:29412）；comptime-len-array 优雅拒转 tests-fail（函数调用
  长度数组判泛型——改善方向已注）。
- V73.5 第二批 14 探针（对齐/易变/重解释指针、enum/float 转换、
  asm、SIMD 聚合、memset、comptime 展开、optional 指针、哨兵切片、
  嵌套泛型容器）：13 PASS 转正 tests/（aligncast/asm/comptime-var/
  enumfromint/float-roundtrip/intfromenum/memset/muladd/optional-ptr/
  ptrcast/reduce/sentinel-slice/volatilecast）；1 RUNFAIL 入账
  （nested-generic 容器崩）。另发现 1 新编译期 bug：
  z_fn 内 `const v = <@ptrCast 指针>.*` 类型错乱拒绝（const-deref-
  binding 入账，与跨段无关）——第二批实验全程用 run-probe.sh 四态
  矩阵 + plain/z_fn 最小对照（t1-t8），零手拼命令行。
- V73.5 首批 14 探针：9 PASS（vector/zip-for/memcpy/constcast/call-mod/
  packed-union/fp-call/@field/@setRuntimeSafety 全正常，转正 tests/）、
  1 REJECT（packed 位字段 → tests-fail）、4 bug（panic ×3 + 段错误 ×1
  → tests-bug/）。结论：常用刁钻构造式覆盖面显著扩展，且守卫未误伤
  任何正常构造式；4 个新 bug 待修。
