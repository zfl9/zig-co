# 修改&反馈循环优化(构建/测试工作流)

> 适用读者:任何环境上的 pi 实例(或人类开发者)。本文档自包含——
> 命令、预期时间、背景坑、验证方法都在这里。时间数据标注了测试环境
> (20 核 / Ubuntu 24.04 / gcc14),其他机器按比例参考。

## 0. 一分钟结论

| 环节 | 优化前 | 优化后 | 手段 |
|---|---|---|---|
| 编译器全量构建(改 src) | 7-8 分钟 | **4m17s** | build-fast.sh 去掉 `-Denable-llvm`(只带自研后端) |
| 语法验证(改 Parse/AstGen 后) | (无) | **0.03s** | `zig ast-check` |
| 编译正确性验证 | 10s(build-exe) | **~5s** | `-fno-emit-bin`(跳过链接) |
| 完整编译+运行 | 10s | 10s | `build-exe`(需要运行时) |
| 缓存 | 每次 `rm -rf ~/.cache/zig` | **不清**(编译器哈希变自动失效) | 仅 ZIR 布局变更才清 |

配套脚本:`work/test.sh`(见 §3)。

## 1. 构建循环(改编译器源码后)

### 1.1 现状与瓶颈

- 主构建命令:`./work/build-fast.sh`(zig2 官方编译器增量构建 stage3)
- 改 `Sema.zig`(3 万行)一行 ≈ **4m23s**;改 `Zcu.zig`(小文件)≈ **8m12s**
- `-j6` vs `-j16`(20 核机器)无差异 → 瓶颈不是并行度,而是:
  **单文件重分析 + 400MB+ 可执行文件的链接**
- zig2 的增量缓存是"文件级 + import 依赖传播":改 `Zcu.zig`(被 Sema/PerThread
  等广泛 import)→ 依赖者全量重编,反而比改 Sema.zig 慢

**结论:zig2 增量对编译器源码的加速有限;去掉 LLVM 是最有效的一刀。**

### 1.2 去掉 LLVM 后端(已落实,2026-08-15)

`work/build-fast.sh` 中:
```bash
# 之前(带 LLVM):
build/zig2 build ... -Denable-llvm -Dconfig_h=build/config.h -Dno-langref -j6 -Doptimize=Debug
# 现在(只带自研 x86_64 后端):
build/zig2 build ... -Dconfig_h=build/config.h -Dno-langref -j16 -Doptimize=Debug
```

效果:
- 全量构建 **7-8 分钟 → 4m17s**;stage3 二进制 477MB → 457MB
- **自研后端对 z 原语全测试兼容**(12+ 用例 Debug + ReleaseFast 全绿,
  含 z_call 嵌套/帧 locals/综合场景)——见 `examples/` 与 /tmp 测试矩阵
- 编译用户代码时自研后端可正常工作(0.15 的 x86_64 后端较完整)

备份:`work/build-fast.sh.llvm`(需要 LLVM 后端对照/排查时恢复用)。
`work/build.sh`(cmake 全量,首次构建)保留 LLVM(`ZIG_SHARED_LLVM=on`)作为对照。

**注意事项(踩过的坑)**:
- 自研后端对"帧槽指针"的 DWARF 调试信息(genLocalDebugInfo)不支持 →
  z_fn 里跳过了 dbg 指令(一期,见 progress.md 帧 locals 一节)
- 若遇到自研后端不支持的新 AIR 形态,先用 `build-fast.sh.llvm` 对照
  (确认是后端能力问题还是 z 实现 bug)

### 1.3 为什么不用 ReleaseFast 的 stage3

- stage3(Debug)构建:zig2 编译它时 Debug 优化少 → 构建快
- stage3(Debug)运行(编译用户代码):慢一些(测试 ~10s)
- 权衡:构建是主要耗时(每天几十轮 × 4-5 分钟),Debug 更优
- Debug 的断言/panic 消息对排查 z 实现问题(坑 12 等)不可替代

## 2. 测试循环(编译用户代码)

### 2.1 各验证层次与时间

```bash
Z=/path/to/build/stage3/bin/zig

# 语法层(改 Parse.zig/AstGen.zig 后)——秒级
zig ast-check test.zig                       # 0.03s

# 编译正确性(Sema/AIR/codegen 错误)——跳过链接
zig build-exe test.zig -fno-emit-bin         # ~5s(首次 ~10s,含 std 分析)

# 完整编译+运行
zig build-exe test.zig -femit-bin=test && ./test   # ~10s

# 只编译不链接(等价的另一个入口)
zig build-obj test.zig -femit-bin=test.o     # ~6s
```

### 2.2 缓存策略

- **日常不清 `~/.cache/zig`**:zig 的缓存 key 含编译器哈希——改了编译器后
  std 库缓存自动失效重编,不清也一样;保留缓存时命中 ~6s
- **仅 ZIR 布局/语法层变更才清**(坑 8 的场景):
  ```bash
  rm -rf ~/.cache/zig .zig-cache
  ```
- 判断"是否 ZIR 布局变更":改的是 `lib/std/zig/Zir.zig` 的指令布局/
  Tag 枚举、AstGen 生成形态 → 清;只改 Sema 逻辑 → 不清

### 2.3 test.sh 脚本(已提交)

```bash
work/test.sh <file.zig> --ast       # 语法验证(0.03s)
work/test.sh <file.zig>             # 编译验证(跳过链接,~5s)
work/test.sh <file.zig> --run       # 完整编译+运行
work/test.sh <file.zig> --release   # ReleaseFast
```
脚本把测试文件放在 /tmp,输出同名二进制。

## 3. 其他环境的适配

- **gcc 主版本检测**(坑 14/15/19):build.sh/build-fast.sh 自动判断
  gcc ≥ 16 用显式 target,否则 native——换机器无需改
- **LLVM 前缀检测**:build.sh 找 `/usr/lib/llvm-20` 或 `/usr/lib/llvm20`
- 本机 20 核:若机器核数少,`-j16` 可调回 `-j6`(实测并行度影响小)

## 4. 关联记录

- 坑 8/8b:ZIR 布局变更清缓存;坑 14/15/19:target 与 LLVM 链接
- 帧 locals 实现与坑 36/37(regenerateZFnLoads 需自己 put inst_map):
  见 `docs/progress.md` 尾部
- 测试矩阵:min5-min26 覆盖 z_yield/z_call/@zResume/@zResult/帧 locals/
  多 z_call 点/嵌套/综合场景;`examples/hello_z.zig`、`examples/zcall_nested.zig`

## G4 之后:LLVM 版构建(2026-08-16)

- `work/build-fast.sh.llvm`(带 `-Denable-llvm`,LLVM 20 动态链接)——G4 验证用
  - 增量构建 ≈ 4m20s(与无 LLVM 版接近;477MB 二进制)
  - LLVM 版二进制备份:`work/zig-llvm-bin`(无 LLVM 构建会覆盖 stage3/bin/zig)
  - 用 LLVM 版跑 tests/:用户代码走 LLVM 后端(blockaddress + indirectbr)
- 无 LLVM 版(stage3/bin/zig)仍为日常迭代主力(链接快,自研 x86_64 后端)
