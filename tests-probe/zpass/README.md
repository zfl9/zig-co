# z-pass 探针（Sema 标记发射＋签名链阶段）

> 约定：`work/tmp/` 是草稿纸（GC＋gitignore），可同步的探针一律放这里。
> 每个文件头注释写期望结果。`TODO (LLVM)` = Sema 通过、待 z_lower 展开。

## L2a/L2b 运行时闭环（链接成功＋RUN=0）
- l2a-spawn0 / l2a-spawn-yielded / l2a-spawn-ifcond / l2a-spawn-param（void R）
- l2b-r-done（非 void R；spawn yield＋resume done，out==99＋payload==7，P0b 闭环）
## L2c resume（caller 侧展开，RUN=0）
- l2c-resume-min（void R＋空 ResumeArg；yield→resume→done）
- custommeta（非 void R＋真实 ResumeArg 入槽；已复绿）
## L2c-yield 值物化（callee 侧，RUN=0）
- l2c-yield-arg（ld0 直连：紧随 chunk 用 resume 点 load）
- l2c-yield-spill（frame 路径：隔 chunk 用，二次 resume 改写后仍得首值）
## L2c-cancel（caller 侧，RUN=0）
- l2c-cancel-min（双 yield：cancel 驱动＋canceling 置位；二次 cancel 跳过仍 yielded；resume 收尾 done）
## L2b 泛型实例（RUN=0）
- genspawn（双实例 spawn；模板登记＋实例三级回退 generic_owner owner_nav）
## L2d compositor 纯转发（z_call 链，RUN=0）
- arityok（comp z_call leaf（带参）→ yield → resume 链 → done）
- litresume（comp 链＋字面量 @resume/@cancel 直传；root 驱动全链）
- t3a-comp-param（comp 用户参数 → z_call 实参 → leaf 全局副作用，resume 二次后验）
- t3b-comp-multi（顺序双 z_call：A/B 各自 yield 段序推进）
- t3c2-comp-nested（outer→inner→leaf 嵌套链，三次 resume 全链升降）
- t3c-comp-nested（嵌套＋段尾代码 g=5/6：尾代码按链复制，终局执行一次）
## 通过 Sema（待 pass 展开）
- taskanno（@Task 注解/switch 全分支；无 spawn 驱动）
- arityok（compositor，L2c/d）
## 拒绝（消息即断言）
- mix / empty / plaincall / fnptr / fnptr2 / ct2 / ext / inl / arity / arity2
## 上游行为锚点
- genrule（comptime 参数须 positional 实传；`gen(u32)` 单参具现上游亦拒）
