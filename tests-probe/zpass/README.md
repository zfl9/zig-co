# z-pass 探针（Sema 标记发射＋签名链阶段）

> 约定：`work/tmp/` 是草稿纸（GC＋gitignore），可同步的探针一律放这里。
> 每个文件头注释写期望结果。`TODO (LLVM)` = Sema 通过、待 z_lower 展开。

## 通过 Sema（待 pass 展开）
- litresume / genspawn / taskanno / custommeta / arityok
## L2a 运行时闭环（链接成功＋RUN=0）
- l2a-spawn0 / l2a-spawn-yielded / l2a-spawn-ifcond / l2a-spawn-param
## 拒绝（消息即断言）
- mix / empty / plaincall / fnptr / fnptr2 / ct2 / ext / inl / arity / arity2
## 上游行为锚点
- genrule（comptime 参数须 positional 实传；`gen(u32)` 单参具现上游亦拒）
