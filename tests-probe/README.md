# tests-probe —— 探针暂存区（版本控制）

> 探针 = 未定性的刁钻构造式最小复现。**不转正不落账，清空是本目录的
> 常态**。当前含 z-pass 阶段探针（见下「z-pass 探针」分区）。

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

## z-pass 探针（2026-09，z-pass 分支语义展开）

> 约定：`work/tmp/` 是草稿纸（GC＋gitignore），可同步的探针一律放这里。
> 每个文件头注释写期望结果。`TODO (LLVM)` = Sema 通过、待 z_lower 展开。
> 驱动：`./work/run-probe.sh -j8`（PASS＝编译＋RUN＝0；REJECT 消息即断言）。

### L2a/L2b 运行时闭环（链接成功＋RUN=0）
- l2a-spawn0 / l2a-spawn-yielded / l2a-spawn-ifcond / l2a-spawn-param（void R）
- l2b-r-done（非 void R；spawn yield＋resume done，out==99＋payload==7，P0b 闭环）
### L2c resume（caller 侧展开，RUN=0）
- l2c-resume-min（void R＋空 ResumeArg；yield→resume→done）
- meta-custom-result-fd（非 void R＋真实 ResumeArg 入槽；已复绿）
### L2c-yield 值物化（callee 侧，RUN=0）
- l2c-yield-arg（ld0 直连：紧随 chunk 用 resume 点 load）
- l2c-yield-spill（frame 路径：隔 chunk 用，二次 resume 改写后仍得首值）
### L2c-cancel（caller 侧，RUN=0）
- l2c-cancel-min（双 yield：cancel 驱动＋canceling 置位；二次 cancel 跳过仍 yielded；resume 收尾 canceled）
- cancel-final-state（单 yield：cancel 驱动即终局 .canceled；无 cancel 对照 .done 见 l2c-resume-min）
### L2b 泛型实例（RUN=0）
- generic-spawn-two-instances（双实例 spawn；模板登记＋实例三级回退 generic_owner owner_nav）
### L2d compositor 链（z_call，RUN=0）
- comp-passthrough-min（comp z_call leaf（带参）→ yield → resume 链 → done）
- resume-cancel-literal-args（comp 链＋字面量 @resume/@cancel 直传；root 驱动全链）
- comp-param-single-site（comp 用户参数 → z_call 实参 → leaf 全局副作用，resume 二次后验）
- comp-two-sites-seq（顺序双 z_call：A/B 各自 yield 段序推进）
- comp-nested-passthrough（outer→inner→leaf 嵌套链，三次 resume 全链升降）
- comp-nested-with-tail（嵌套＋段尾代码 g=5/6：尾代码按链复制，终局执行一次）
- comp-midcode-between-sites（段间代码：双 z_call 间 pre/mid/tail 全局副作用＋段内 def-use，多 resume 不重跑）
- comp-plaincall-in-seg（段间普通 call：带参返回值＋void call 死值；Call extra 深拷＋remap）
- comp-arg-from-prev-seg（z_call 实参指紧前段 def：setup 链 remap＋重调链子帧槽回传）
- comp-arg-from-pre-seg（z_call(0) 实参指 pre0：label 0 链 clone remap，resume_0 槽回传）
- comp-nonvoid-ret-single（comp 非 void R：单 z_call void 子 actor，result 指针各链尾 store）
- comp-nonvoid-ret-two-sites（comp 非 void R 双 z_call：pre/mid/tail＋非 void R 共存，done payload 验证）
- comp-nonvoid-child-next-seg（z_call 子 actor 非 void R：栈 local＋done 后 load，结果紧后段用）
- comp-nonvoid-mid-use（非 void z_call 结果 mid 用＋第二 z_call＋comp 自身 R：精确 R local）
- comp-nonvoid-cross-two-segs（zres 统一：非 void marker 结果跨 ≥2 段 → 精确 R spill 槽）
- argspill-cross-seg-arg（切片 3：z_call 实参指跨段 def → 帧槽 load 全链正确）
- comp-ret-spill-cross-segs（ret 跨段 def：seg0 def 作返回值 → 链尾帧 load）
- comp-nested-nonvoid-u32（深度嵌套非 void R：outer→inner comp u32 链＋跨段 spill）
- cancelrewind-comp-truncate（comp 强制回卷：cancel 后续 z_call 不执行，g 停 11＋.canceled）
### locals spill 切片1（段内 def 跨段 use → frame.locals 槽，RUN=0）
- comp-spill-pre0-cross-calls（seg0 def x 跨 2 z_call 存活 → 尾段 use；leafB 无参）
- comp-spill-mid-cross-call（mid 段 def y 跨 1 z_call → 尾段 use；leafB(100) 带参）
- comp-spill-pre0-with-arg（seg0 def x 跨 2 z_call ＋ 带参 z_call(1) 组合）
- comp-nospill-arg-control（对照组：无跨段 def，带参链正常）
### 通过 Sema（待 pass 展开）
- task-anno-switch-arms（@Task 注解/switch 全分支；无 spawn 驱动）
### 拒绝（消息即断言）
- rej-mix-yield-zcall / rej-zfn-empty / rej-direct-call-zfn / rej-zfn-address / rej-zfn-as-fnptr / rej-zcall-in-comptime / rej-zfn-no-body / rej-zfn-inline / rej-zcall-arg-missing / rej-zcall-arg-extra
### 上游行为锚点
- anchor-generic-positional-args（comptime 参数须 positional 实传；`gen(u32)` 单参具现上游亦拒）

### 边界普查（bnd-*，P4 阶段，40 例）

- **每个文件头注释即 spec**（期望结果 ＋ 手算值）；逐刀设计与结论见
  `docs/sessions/2026-09-05-zpass-step1.md §7.40–§7.53`。
- 家族：if/else 值流（`bnd-if-*`）／defer-errdefer（`bnd-*-plain`、`bnd-*-suspend`）／
  while 捕获（`bnd-while-*`）／循环内挂起（`bnd-loop-*`、`bnd-for-yield`）／
  容器（`bnd-switch-yield`、`bnd-try-yield`、`bnd-nested-block`、`bnd-while-cond`）／
  值流（`bnd-addr-local`、`bnd-slice-derive`、`bnd-errunion-ret`、`bnd-errdefer-fired`）／
  事件循环（`bnd-event-loop`）／跨挂起嵌套用点（`bnd-nested-def-use`，§7.53）／
  拒绝类（`rej-*`，见上「拒绝」节）。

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
