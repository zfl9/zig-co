# 修改&反馈循环优化(构建/测试工作流)

> 适用读者:任何环境上的 pi 实例(或人类开发者)。本文档自包含——
> 命令、预期时间、背景坑、验证方法都在这里。时间数据标注了测试环境
> (20 核 / Ubuntu 24.04 / gcc14),其他机器按比例参考。

## 0. 一分钟结论

| 环节 | 优化前 | 优化后 | 手段 |
|---|---|---|---|
| 编译器自身生成后端 | native x86_64（Debug） | **LLVM codegen（Debug）** | build-fast.sh 默认 `llvmgen` 模式（`-Duse-llvm`） |
| 编译用户代码（minN.zig 测试） | ~9.4s | **~3.05s（快 3 倍）** | 同上（LLVM 即使 -O0 也有指令选择优化） |
| 编译器全量构建(改 src) | 4-7 分钟 | 4-7 分钟（llvmgen 首次约 8-10 分钟） | build-fast.sh 增量 |
| 语法验证(改 Parse/AstGen 后) | (无) | **0.03s** | `zig ast-check` |
| 编译正确性验证 | 10s(build-exe) | **~3s** | `-fno-emit-bin`(跳过链接) |
| 缓存 | 每次 `rm -rf ~/.cache/zig` | **不清**(编译器哈希变自动失效) | 仅 ZIR 布局变更才清 |

配套脚本:`work/ztest.sh`(见 §3)、`work/build-fast.sh`(见 §1)。
完整实验记录与数据:`docs/compiler-perf.md`。

## 1. 构建循环(改编译器源码后)

### 1.1 现状与瓶颈

- 主构建命令:`./work/build-fast.sh`(zig2 官方编译器增量构建 stage3)
- **三模式(2026-08-16)**:`llvmgen`(默认,LLVM 生成自身→stage3-llvmgen)/
  `native`(自研→stage3)/`llvm`(-Denable-llvm→stage3)
- 改 `Sema.zig`(3 万行)一行 ≈ 4-7 分钟(llvmgen 模式增量耗时待实测);
  改 `Zcu.zig`(小文件)≈ 8m12s(native)
- `-j6` vs `-j16`(20 核机器)无差异 → 瓶颈不是并行度,而是:
  **单文件重分析 + 大二进制链接**
- zig2 的增量缓存是"文件级 + import 依赖传播":改 `Zcu.zig`(被 Sema/PerThread
  等广泛 import)→ 依赖者全量重编,反而比改 Sema.zig 慢

**2026-08-16 定案:日常主力 = llvmgen 模式**(Debug 可调试 + LLVM 生成自身快 3 倍,
44/44 全绿,详见 docs/compiler-perf.md)。

### 1.2 三模式构建(2026-08-16 落实)

```bash
work/build-fast.sh              # llvmgen 默认: -Duse-llvm, 输出 build/stage3-llvmgen
work/build-fast.sh native       # 自研后端, 输出 build/stage3
work/build-fast.sh llvm         # -Denable-llvm, 输出 build/stage3 (LLVM 用户后端对照)
```

**llvmgen 模式关键点**:
- `-Duse-llvm` → zig2 用 LLVM 后端生成 stage3/zig 二进制自身(不是 -Denable-llvm!)
- 不带 `-Denable-llvm` → 生成的 zig 无 LLVM 用户后端(用户代码仍走自研后端)
- 产物 101MB(vs native 458MB);全矩阵 44/44 全绿
- 后端选项注意:**`-fllvm` 小写**(大写 -fLLVM 报 unrecognized);zig2 自带 LLVM 后端能力

**注意事项(踩过的坑)**:
- 自研后端对"帧槽指针"的 DWARF 调试信息(genLocalDebugInfo)不支持 →
  z_fn 里跳过了 dbg 指令(一期,见 progress.md 帧 locals 一节)
- 若遇到自研后端不支持的新 AIR 形态,先用 `work/build-fast.sh llvm` 对照
  (确认是后端能力问题还是 z 实现 bug)

### 1.3 为什么不用 ReleaseFast 的 stage3

- stage3(Debug)构建:zig2 编译它时 Debug 优化少 → 构建快
- stage3(Debug)运行(编译用户代码):llvmgen 模式 ~3s(native 9.4s)
- ReleaseSafe/ReleaseFast 曾被考虑,但存在 panic 堆栈信息缺陷(debug 信息默认被
  strip、no-strip 有 bug,2026-08-16 调研) → 优先 LLVM codegen 路线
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

### 2.3 ztest.sh 脚本(已提交)

```bash
work/ztest.sh <file.zig> --ast       # 语法验证(0.03s)
work/ztest.sh <file.zig>             # 编译验证(跳过链接,~5s)
work/ztest.sh <file.zig> --run       # 完整编译+运行
work/ztest.sh <file.zig> --release   # ReleaseFast
```
脚本把测试文件放在 /tmp,输出同名二进制。

## 3. 其他环境的适配

- **gcc 主版本检测**(坑 14/15/19):build.sh/build-fast.sh 自动判断
  gcc ≥ 16 用显式 target,否则 native——换机器无需改
- **LLVM 前缀检测**:build.sh 找 `/usr/lib/llvm-20` 或 `/usr/lib/llvm20`
- 本机 20 核:若机器核数少,`-j16` 可调回 `-j6`(实测并行度影响小)

## 4. 关联记录

- 坑 8/8b:ZIR 布局变更清缓存;坑 14/15/19:target 与 LLVM 链接
- 编译器自身性能实验(LLVM-gen vs native):`docs/compiler-perf.md`
- 帧 locals 实现与坑 36/37(regenerateZFnLoads 需自己 put inst_map):
  见 `docs/progress.md` 尾部
- 测试矩阵:min1-min43 + minz 覆盖 z_yield/z_call/@zResume/@zResult/帧 locals/
  多 z_call 点/嵌套/综合场景/分支内 z_call/循环内 z_call;`examples/hello_z.zig`

## G4 之后:LLVM 版构建(2026-08-16)

- `work/build-fast.sh llvm`(带 `-Denable-llvm`,LLVM 20 动态链接)——G4 验证用
  - 增量构建 ≈ 4m20s(与无 LLVM 版接近;478MB 二进制)
  - LLVM 版二进制备份:`work/zig-llvm-bin`(native/llvm 构建会覆盖 stage3/bin/zig)
  - 用 LLVM 版跑 tests/:用户代码走 LLVM 后端(blockaddress + indirectbr)
- 日常主力 = llvmgen(stage3-llvmgen/bin/zig):LLVM 生成自身 + 自研用户后端,
  编译用户代码 3.05s(native 9.4s),见 docs/compiler-perf.md

## 工作文件收纳纪律（2026-08-26 定稿，家/公司双环境同步场景）

背景:本项目在 WSL2(家)与公司机之间靠 git 互相同步进度;/tmp(tmpfs)曾堆积
1688 项/16G 调试产物且跨机不可见、难清理。定稿如下:

1. **非必要不使用 /tmp**。临时文件一律落项目内目录——随仓库同步、可管理、
   可清理;必要目录已 gitignore(work/tmp、work/run、work/diag、work/*.log、
   .zig-cache、.zig-global-cache 等,见根 .gitignore)
2. **默认落点 `work/tmp/`**:build-fast.sh/run-all.sh 已 export TMPDIR 指向它,
   手动实验也优先用它;run-all.sh 产物落 work/run/,诊断落 work/diag/
   **work/ 目录布局**:
   | 目录 | 用途 | gitignore |
   |---|---|---|
   | work/log/ | **脚本自治落盘**：build-fast/run-all/build-cmake 内部 tee 写入
     （<名>-<模式>-<时间戳>.log + latest 链接 + <名>-<模式>.pid 轮询句柄），
     退出自动展示错误摘要；调用者无需手动重定向 | 内容忽略 |
   | work/tmp/ | 链接临时/手动实验(TMPDIR,脚本自动清 6h+) | 整目录 |
   | work/run/ | 矩阵/ztest 运行产物(每实例 zrun_<pid>/ 子目录) | 整目录 |
   | work/diag/ | 编译器诊断插桩输出 | 整目录 |
   work 根下禁止新建散件(*.log/*.pid/*.txt 一律进上述子目录)
3. **缓存收拢项目根**:`.zig-cache` + `.zig-global-cache`(run-all.sh 版本戳
   守卫+预算制自动管理);绝不使用默认 ~/.cache/zig(同名版本串撞键假编译)
4. `/tmp/zig-co/` 仅作最后兑底(如工具强制要求 /tmp 绝对路径),一键清理
   `rm -rf /tmp/zig-co/*`;禁止在 /tmp 根下新建散件
5. 编译器源码不得硬编码任何临时路径;历史 session/handoff 文档中出现的
   /tmp 命令为当时实录,现行操作一律按本规约
