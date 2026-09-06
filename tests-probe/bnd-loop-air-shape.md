# 循环挂起 AIR 形状取证（bnd-loop-suspend-min）

while (i < n) : (i += 1) { _ = @yield(); } 的 leaf AIR（上游 Sema 0.15.2）：

    %6  = alloc(*u32)          <- main body0 顶层（var i，非 block 内）
    %7  = store_safe(%6, 0)
    %9  = block(void, {
      %10 = loop(noreturn, {
        %11 = block(void, {          <- loop 体块（cond 计算所在）
          %13 = load(%6)
          %14 = cmp_lt(%13, %0)
          %28 = cond_br(%14, then: {
            [yield %17] ... [load/add/store i+=1] br %11   <- 臂尾回跳 loop 体块
          }, else: {
            br %9                    <- 退出循环块
          })
        })
        %29 = repeat(%10)
      })
    })
    %31 = load(%6) ... ret

关键点：
1. cond_br then 臂尾 = br %11（回跳 loop 体块 → 重算 cond），repeat 在 loop body 尾。
2. resume 直入 R 段（yield 后）→ 执行臂内余下（i+=1）→ br%11 回跳 → cond 重算
   → 下一轮从 then 臂头重进 → 重新遇 yield（正确新一轮挂起）。
   循环语义天然正确，resume 不跳轮。
3. 挂起点其实在 cond_br 的 then 臂（现有 splice 支持），差别仅外层包 loop。
4. var i 是 alloc（main 顶层），跨挂起经内存天然安全（plant 下 alloc 仍需确认帧化与否）。
5. 循环体内多层嵌套（loop_body 内再有 block/if）时挂起臂的祖先链含 loop_body。

门现状：形状门 418 suspendInLoop()（loop_depth>0 即拒）＋per-yield 552 同款＋ret 预门 591。
最小放行切片：挂起臂 = cond_br then/else 或 block（祖先可含 loop），slot != loop_body；
loop_body 直挂起仍拒。return 在 loop 内暂拒（ret-loop-nyi 保留）。
