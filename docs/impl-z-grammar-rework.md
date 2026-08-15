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
- [ ] **T6 使用域显式检查**:z_call/z_yield 加 func_is_z_fn 检查(报错消息
  修正: "can only be used inside a z_fn")
- [ ] **T7 回归与收尾**:全量测试 + 文档更新 + git 提交推送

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
