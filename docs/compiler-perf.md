# 编译器自身性能实验：native vs LLVM codegen（Debug 构建）

> ⚠ **历史记录（2026-08-16）**：自研 native 后端已于 V86 移除（见 docs/backend-slim-v86.md），
> 本实验的对照对象已不存在。保留作为性能决策参考：LLVM 用户后端比 native 快 ~28%。

> 2026-08-16 晚。动机：Debug 版 stage3/zig 编译单个 minN.zig 测试要 5-7 秒，
> 严重拖慢迭代。调查"编译器二进制自身"的生成后端对运行性能的影响。

## 背景：构建链与后端概念区分

| 概念 | 说明 |
|---|---|
| **zig2**（bootstrap） | `work/zig-src/build/zig2`（71MB）。zig1.wasm 编译当前源码树的产物（等价官方每日构建）。**已确认带 LLVM 后端**（`zig2 build-exe -fllvm` 可编译成功）。注意：后端选项是 **`-fllvm`（小写）**，`-fLLVM` 会报 `unrecognized parameter`。无 `version` 命令（development environment core）。 |
| **编译器自身 codegen** | stage3/zig 二进制**如何被生成**（zig2 编译 zig 源码时用 native 还是 LLVM 后端）。`build.zig` 的 `-Duse-llvm` 控制（build.zig:206-208，同时设 use_lld）。 |
| **编译器内置后端** | 生成的 stage3/zig 编译**用户代码**时可用哪些后端。`-Denable-llvm` 控制（build.zig:105，默认 false；config.h 有 LLVM-20 链接信息）。 |

## 实验 1（已完成）：用户代码后端对比（编译器自身同为 native Debug 生成）

两个二进制：native 版（457MB，zig2 默认生成）vs LLVM 版（478MB，`-Denable-llvm`，同样 native 生成自身）。

编译 `min41.zig`（含完整 Sema+CodeGen+链接，Debug 用户代码）：

| 二进制 | 时间 |
|---|---|
| LLVM 版 stage3/zig | 5.16s |
| native 版 stage3/zig | 7.11s |

→ LLVM 用户后端快 ~28%。**但两者自身都是 native Debug 生成的**，瓶颈在编译器自身。

## 实验 2（已完成）：编译器自身 codegen 对比

构建命令（原生增量，不覆盖日常主力，输出到独立 prefix）：

```bash
cd work/zig-src
nohup build/zig2 build --prefix build/stage3-llvmgen --zig-lib-dir lib \
    -Dversion-string=0.15.2 -Dconfig_h=build/config.h -Dno-langref \
    -j16 -Doptimize=Debug -Duse-llvm > ../log/build-llvmgen2.log 2>&1 &
```

- 关键：`-Duse-llvm` → zig2 用 **LLVM 后端生成** stage3/zig 二进制本身
- **未**传 `-Denable-llvm` → 生成的二进制**不带** LLVM 用户后端（用户代码仍走 native），
  与日常主力形态一致，纯对照"自身生成后端"的影响
- 构建时间：首次全量约 8-10 分钟（zig2 wasm2c 编译 + LLVM 后端）；产物 **101MB**
  （native 生成版 458MB）

### 结果（2026-08-16 实测，真冷缓存同源 min41x.zig）

| 编译器自身生成方式 | 编译 min41x.zig | 说明 |
|---|---|---|
| native x86_64 后端（Debug） | **9.4s** | 原日常主力 |
| LLVM 后端（Debug） | **3.05s** | **快 3.08 倍** |

- LLVM 即使 -O0 也有指令选择/寄存器分配优化；native 后端 Debug 为直接翻译
  （无优化）——验证了网上观察
- 功能验证：LLVM-gen 版跑全测试矩阵 **44/44 全绿**（自研后端路径不受影响）
- **LLVM-gen 版已切换为日常迭代主力**（`work/build-fast.sh` 默认模式 llvmgen，
  根目录 `zig` 符号链接同步更新）

### 测量坑（记录）

- zig 可执行文件靠自身路径定位 lib/zig：**备份到 /tmp 后运行秒退**
  （`unable to find zig installation directory`），对比需保持 `bin/zig` + `lib/` 结构
- zig 全局缓存按源码哈希命中：对比前需改文件名/内容（真冷缓存）

## 实验 3（待做）：LLVM-gen 的增量构建耗时

- 日常迭代：改 Sema.zig 后 llvmgen 模式增量构建耗时待实测（vs native 模式 4-7 分钟）
- 若增量也显著变慢，备选：日常用 native 增量（快），定期同步 llvmgen 版跑全矩阵
