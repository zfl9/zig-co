# 大瘦身 V86：移除自研后端，LLVM 唯一机器码后端

> 2026-08-30 决定：完全移除自研 native 后端，只保留 LLVM（机器码）+ C（bootstrap）。
> 本文档记录决策依据、实施步骤（Step1-6）、保留/删除清单与后续维护原则。

## 1. 决策依据

- 自研后端（x86_64 19.5 万行 regalloc）从 V62 到 V84 持续出边界 bug
  （spill/resurrect/快照覆盖族），本轮 nested-generic-cross 又暴露 2 个新回归
  （zfn-try-two-call、try-unwrap-snapshot），均为自研后端专属——LLVM 下全绿。
- LLVM 是数十年锤炼的成熟后端，z 扩展在 LLVM 路径支持完整
  （airLabel/airLabelAddr/airIndirectJump/airTry/airZStoreIndex/... + genBody 段布局）。
- 决定性验证：LLVM 矩阵基线 268/0 全绿；2 个回归用例在 LLVM 下全绿。

## 2. 自举链研究结论（C 后端必须保留）

```
zig1.wasm → wasm2c → zig1（纯 C，无 LLVM）
   └─ zig1 用 C 后端（build-exe -ofmt=c -OReleaseSmall）生成 zig2.c
        └─ zig2（C++，带 LLVM）用 LLVM 后端构建 stage3
```

- **C 后端（codegen/c.zig）不能删**——自举链 stage1→stage2 的翻译器。
- 自研 arch 后端只服务"生成可执行代码"路径，自举链不经过，可删。

## 3. 实施步骤（每步提交）

| Step | 提交 | 内容 |
|---|---|---|
| Step1 | ab356028 | zigBackend 收敛：恒返回 stage2_llvm（ofmt==.c 走 stage2_c）；use_llvm 参数保留兼容（-fllvm/-fno-llvm 静默忽略）；Config.zig use_llvm 推导恒 true |
| Step2 | ddc8a82e | codegen.zig 派发收敛：importBackend/devFeatureForBackend/AnyMir/legalizeFeatures 只留 llvm+c；generateFunction 只留 c；emitFunction/generateLazyFunction 不可达壳；link/Wasm.zig updateFunc 不可达壳 |
| Step3 | 986daf9d | 各文件 backend switch 分支收敛：Compilation/InternPool/Type/Zcu/PerThread 删 stage2_* 自研分支（Zig 穷尽性要求 else 而非 _） |
| Step4 | 7c130989 | 删除 sparc64 后端（5 文件 7621 行，无任何引用） |
| Step5 | b9a2e3ba | 脚本改造：build-fast.sh 删 native 模式；run-all.sh 删 --x86_64 |
| Step5b | 6c5f2707 | run-all.sh 彻底精简（CI 脚本无 port 负担）：删 --llvm/--x86_64 参数与 LLVM_MODE/EXTRA_FLAGS |
| Step6 | 6f9d4463 | docs/discussions/2026-08-31-backend-slim-v86.md（本文档） |
| fix1 | ea6c07bd | C 后端回归修复：ofmt==.c 时跳过 LLVM 检查走 C 后端（bootstrap 链断裂，全链路验证抓到） |
| fix2 | 93cc8c35 | Zcu.zig t.@"resume"() 转义——官方 zig1.wasm tokenizer 兼容（全链路验证抓到） |
| async1 | 99664a64 | 删除旧 async 残留关键字/内置（suspend/anyframe/@frame/@Frame）+ 前端拦截测试 |

## 4. 保留/删除清单

**删除**：
- `arch/sparc64/` 全部（5 文件，无引用）
- 编译产物中的自研代码生成器（nm 验证 0 符号——importBackend 不再引用，lazy 编译不产出）

**保留**（LLVM/链接器依赖，且利于 port 到新上游）：
- `arch/x86_64/abi.zig`（llvm.zig 用）、`bits.zig`/`encoder.zig`/`Disassembler.zig`（Dwarf/MachO/Elf 重定位）
- `arch/riscv64/abi.zig`（llvm.zig 用）、`encoding.zig`（link/riscv.zig 用）
- `arch/wasm/CodeGen.zig`（wasm 链接器依赖 typeToValtype/firstParamSRet）
- `codegen/spirv/`（SPIR-V 链接器依赖）
- `arch/x86_64/CodeGen.zig` 等自研代码生成器文件（依赖链纠缠：被 abi.zig 的
  RegisterManagerFn 引用，删除需改逻辑；lazy 编译零成本，保留）

**保留的代码生成器虽然文件在源码树，但已不在编译产物**——zig 天然 lazy
分析/编译，importBackend 不引用即零成本。这对后续 port 到新上游（z 语义）
至关重要：这些文件是 z 扩展在自研后端的完整实现参照。

## 5. 维护原则

- **上游升级（port）**：arch/ 下保留文件随上游更新即可，z 语义改动集中在
  Sema.zig / codegen/llvm.zig / Air.zig（LLVM 路径），无自研后端维护负担。
- **测试**：单矩阵（LLVM），run-all.sh 默认恒 LLVM。
- **调试**：寄存器级日志（--debug-log tracking）随自研后端不可用；Sema/AIR
  层日志仍在（LLVM 路径同样可用 --debug-log）。
- **build.zig 的 -Duse-llvm 选项**：已失效（zigBackend 恒 LLVM）但保留兼容。

## 6. 验证

- 全量矩阵 274/0 全绿（268 基线 + 6 个 nested-generic-cross 转正用例）
- -fno-llvm 静默忽略正常（走 LLVM）
- 转正用例：tests/nested-generic-cross{,-nopanic,-nodefer,-only-outer,-only-inner,-double-append}

## 7. 旧 async 残留清理（async1, 99664a64）

**背景**：Zig 官方 0.10.1 时代 async/await 设计（suspend/resume/anyframe/nosuspend/async/await）
在 0.15.2 骨架仍有语法层残留。z 语义已完备（@task/@spawn/@yield/@resume 内置），
这些残留是死代码。step2.6（966c5dea）已删 resume 关键字（与 z 帧方法名冲突），
本步延续同思路删其余。

**删除**（骨架保留不可达，lazy 编译零成本）：
- 关键字：suspend、anyframe（tokenizer + Parse + primitives 同步）
- 内置函数：@frame、@Frame（BuiltinFn + AstGen/AstRlAnnotate 分发同步）
- 附带清理：html_render 的 keyword_resume（step2.6 漏网）

**保留**（合理）：
- nosuspend：std 库 28 处活跃使用（log/SelfInfo/crash_report 等），ROI 低
- @frameAddress：std/debug.zig 栈回溯在用（通用能力非 async 残留）
- Ast @"suspend" tag / ZIR 指令 / Sema stub：骨架保留不可达

**过程修复**：anyframe 类型曾触发 Sema typeHasOnePossibleValue 的 unreachable panic
（primitive_instrs 残留映射）——删映射后走普通标识符解析（use of undeclared identifier）。

**测试**（tests-reject 期望拒绝组，前端拦截无 panic）：
rej-async-{async-kw,await-kw,suspend-kw,anyframe-type,frame-builtin,Frame-builtin}
共 6 用例——矩阵中 expect-fail 验证，abort 计数兜底防 panic 回归。

> **2026-09-12 更正（vendor 重基后的实况）**：本段记载的“删映射／前端拦截”属旧架构阶段，重基到
> vendor 0.15.2 纯上游后已不存在：`primitives.zig` 对本基线无 diff（`anyframe` 仍是上游 primitive），
> `BuiltinFn.zig` 对本基线**零删除**（`@frame`/`@Frame`/`@frameAddress` 仍在册），`Parse.zig` 的
> `.keyword_suspend` 臂与基线逐字节一致，且全量 diff 无一行涉及 async/await/anyframe/frame/suspend 的删除。
> 即 async 系状态（含“async has not been implemented” 存根）完全由**上游**把持，本仓零删除；
> 上述 6 个用例已于 2026-09-12 删除（理由见 `tests-reject/README.md`）。`@frameAddress` 保留的判断不变。
