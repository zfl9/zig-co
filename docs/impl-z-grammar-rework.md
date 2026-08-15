# z 原语形态重构实施进度(2026-08-15 起)

> 依据:docs/discussion-ztask-realignment.md(探讨定案)。
> 状态图例:⬜ 未开始 / 🔄 进行中 / ✅ 完成 / ⏸ 搁置(二期)

## 目标形态(定案汇总)

- 关键字:`z_fn` / `z_spawn` / `z_call`(编译期结构性)
- builtin:`@yield()`(挂起+收事件 T)/ `@resume(rt, args...)`(发事件+推进)
- @zResult **删除**(root 异步闭环无人等结果;子帧 result 槽保留)
- root 配置:`pub const z_setup: zco.SetupConfig`(root src file,decl 懒分析)
- 帧 = `Root{ header: 用户头部, frame: 状态机, event_slot: T }`
- z_call/z_yield 使用域显式检查(只能在 z_fn 内)

## 分步计划

- [x] **T1 语法层重构**:@zResult 删除、z_yield→@yield()、@zResume→@resume
  - 文件:tokenizer/Parse/Ast/AstGen/AstRlAnnotate/BuiltinFn/Zir/print_zir/
    Ast/Render/ZonGen/Sema(约 12 文件)
  - 坑 38:旧 zig2 的 tokenizer 仍认 z_yield 为关键字 → 枚举成员/switch
    分支必须 @"z_yield" 转义(坑 4 精神重演)
  - zirSuspendBlock 返回 void(事件槽 T 在 T4 做);删 synthesizeEventType/
    z_event_ty
  - **新坑 39**:z_call 返回值跨 @yield 使用 → Liveness 残留(%40 load);
    提取 regenerateZCallResults,zirSuspendBlock 边界也重生成(与 z_call
    边界同机制)
  - 清 air dump 调试打点(finalizeZFnDispatch)
- [x] **T2 测试迁移与更新**:min 系列 + n2 移入仓库 tests/(28 个);
  @yield()/@resume 改名、@zResult 去除(协程内 print 或只打信号);
  min8 保留为"预期报错"测试(嵌套块挂起);examples 同步更新;
  Debug 27/28 + RF(min16/21/24/26/ytest1)全绿
- [ ] **T3 z_setup 配置**:SetupConfig 类型(zco 库)+ root 模块 z_setup decl
  查找(缺失报错)+ 帧合成读取 header 类型/T
- [ ] **T4 事件槽与转发**:帧加 event_slot(T);@resume(rt, args...) 打包写入;
  @yield() 返回 T(load 事件槽);无配置时 T=void 纯挂起(兼容)
- [ ] **T5 用户头部合成**:Root = {header, inner};z_spawn 初始化 header 默认值
- [x] **T6 使用域显式检查**:z_call/@yield 加 func_is_z_fn 检查(在
  nested-block 检查之前);报错 "z_call/@yield can only be used inside a
  z_fn"(实测: 普通 fn 里 @yield/z_call 均正确报错)
- [x] **children union(提前实施,用户拍板)**:z_call 严格串行无重叠 →
  union 必定安全;synthesizeFieldUnion(裸 union,runtime_tag=.none,
  隐式 tag 类型经 generateUnionTagTypeSimple,坑18 link_type job)
  - 坑 40: union status 必须 = have_field_types(我们自行填充字段);
    .none 会触发 resolveUnionFieldTypes 重解析 ZIR(我们的 reified
    zir_index 指向 declaration 指令)→ ".extended while .declaration
    active" panic(struct 版有 haveFieldTypes 提前返回所以无恙)
  - 坑 41: 帧是 struct(children 字段访问保持 structFieldPtr),只有
    children→cX 是 union 访问(unionFieldPtr)——4 处访问分层修正
- [ ] **T7 回归与收尾**:全量测试 + 文档更新 + git 提交推送

## 记录在案(原型期搁置,release 必须做)

### 变量 spill 策略(2026-08-15 用户拍板)
- 现状:一期**保守**——所有显式类型变量一律提升到帧槽(不管是否跨挂起);
  隐式类型变量留栈 + 跨挂起使用报错(坑 35)
- 判定:**原型验证期可搁置;最终 release 必须做"按需 spill"**
  ——只有跨 yield 点的 local var 才进帧槽,否则留栈
  (否则生产环境每帧浪费内存——帧是值类型按值存放,槽多 = 栈/帧体大)
- 实现方向:预扫描 ZIR(类似 scanZCallTargets)分析每个 alloc 与挂起点
  的相对位置(定义在挂起点前、use 在后 → 帧槽;否则留栈);
  难点:指针逃逸(p = &x 后跨段用 p)
- 关联:z_alloc_seq/z_yield_seq 检测机制已存在(现在用于隐式变量报错,
  将来可复用于"决定提升")

## 搁置(二期,记录不实施)

- z_self()/z_current() 原语(leaf 注册事件循环)——Q8 未拍板
- 取消机制(cancel + z_call 取消传播)——Q5
- @resume 信号返回值语义确认——Q6(现保留 0/1)
- children union、循环/分支内挂起

## 讨论历史
- 2026-08-15:Q1 定案(删 @zResult)→ 用户指示"继续工作,结合所有讨论",
  建议逐步进行并记录进度 → 本文件建立,T1 开始
- 2026-08-15:T1+T2 完成(坑 38/39 记录)——语法面 = 关键字 z_fn/z_spawn/
  z_call + builtin @yield()/@resume;28 测试 Debug+RF 全绿;提交
- 2026-08-15:T6(使用域检查)+ children union 完成(坑 40/41);测试循环
  去掉 rm -rf ~/.cache/zig(编译器哈希自动失效,保留缓存更快)
