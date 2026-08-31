# 家里 WSL2 交接文档（2026-08-14 晚）

> 面向：家里机器（WSL2 Ubuntu 24.04 LTS）+ pi + deepseek 继续开发。
> 仓库：`git@github.com:zfl9/zig-co.git`（私有，克隆到 **`~/` 下**，如 `/home/zfl9/zig-co`，**不要放 /mnt/c**）。
> 最新提交：`cfa651cd`（z_yield 实施定案）之后补了构建脚本/文档修正（见下文）。

## 0. 当前进度（一句话）

**z_spawn 全链路已端到端运行**（帧分配 → actor 调用 → u8 信号返回，min1 编译运行 exit=0）；
**下一步 = z_yield 真实现 + 入口 switch 分发 + @zResume builtin 驱动**（方案已定案，
见 `docs/progress.md` 尾部"实施定案"节）。

## 1. 环境准备（首次 clone 后一次性）

```bash
# 1. LLVM 20（⚠️ Ubuntu 24.04 官方仓库没有，必须 apt.llvm.org）
wget https://apt.llvm.org/llvm.sh && chmod +x llvm.sh && sudo ./llvm.sh 20 && rm llvm.sh
/usr/lib/llvm-20/bin/llvm-config --version   # 验证 20.1.x

# 2. 其余依赖 + 引导 zig 0.15.2（官方二进制）
sudo apt install cmake gcc g++ git
# zig 0.15.2: 官网下载 x86_64-linux 版，放 PATH（如 /usr/local/bin/zig）
zig version   # 0.15.2

# 3. clone + 验证脚本可用
git clone git@github.com:zfl9/zig-co.git && cd zig-co
```

**WSL2 内存**（构建峰值 6–8GB）：`C:\Users\<user>\.wslconfig` 加 `memory=12GB
processors=8 swap=8GB`，然后 `wsl --shutdown` 重启；内存不足降 `-j6`。

## 2. 构建（⚠️ 必须混合模式，坑 13）

**坑 13（昨晚的教训）**：纯 Release 构建的 stage3 **没有调试信息**——编译器自身 panic
时零输出（SIGSEGV）、gdb 全 ???，无法排查。**必须 `-DZIG_STAGE3_OPTIMIZE=Debug`**
（fork 的 CMakeLists 新增开关，自动不 strip）。

```bash
cd ~/zig-co
./work/build.sh          # 全量构建（首次/语法层大改）：configure + 清缓存 + build
                         # 约 20-30 分钟（机器 8 核以上；-j6 内存 7G 左右）
./work/build-fast.sh     # 增量构建（改 src/*.zig / lib/std/zig/*.zig 后）
                         # ≈ 5 分钟（改 Sema.zig）/ 2-3 分钟（小文件）
```

- 脚本自动检测 LLVM 前缀（Ubuntu `/usr/lib/llvm-20`，Arch `/usr/lib/llvm20`）
- build.sh 会清缓存（坑 8：ZIR 布局变更后必须清 `~/.cache/zig` + `.zig-cache`）
- **改 src 或 std 后务必用 build-fast.sh**，不要跑 cmake 全流程（7–17 分钟）
- 显式 target `x86_64-linux-gnu.2.39` = Ubuntu 24.04 系统 glibc 2.39，完全匹配

## 3. 验证命令（构建后必测）

```bash
Z=work/zig-src/build/stage3/bin/zig
$Z version                                  # 0.15.2
# 最小回归（z_spawn 全链路，必须 emit + 运行，不能只用 -fno-emit-bin）
$Z build-exe /tmp/min1.zig -O Debug -femit-bin=/tmp/min1 && /tmp/min1 && echo OK
$Z build-exe /tmp/min1.zig -O ReleaseFast -fstrip -femit-bin=/tmp/min1rf && /tmp/min1rf && echo OK
# 错误报告回归（z_yield 仍是报错桩，应精确报错不 panic）
$Z build-exe examples/hello_z.zig -fno-emit-bin   # 应输出 "z_yield: ... not implemented yet"
```

`/tmp/min1.zig` 内容（本机测试文件，若没有则重建）：
```zig
z_fn counter() void {}
pub fn main() void {
    const root = z_spawn counter();
    _ = root;
}
```

## 4. 下一步任务（已定案，见 docs/progress.md 尾部）

1. **z_yield 真实现**（zirSuspendBlock，Sema.zig）：编号 k（sema.z_yield_seq）→ 记录
   段边界（block.instructions.len）→ `store self.index = 2k` → `ret 0`（u8 类型化常量，
   用现成的 `zYieldDoneSignal()` 模式改造成"yield 信号"）
2. **入口 switch 分发**（预扫描 ZIR 数 z_yield → 占位 block_0..block_N + switch_br
   → 段块 body 回填）——机制已全部确认：AIR 块 = 指令索引列表（body 物理顺序任意）、
   post_hoc 占位后填模式（Sema.zig:18827 ensurePostHoc / 6083 resolveAnalyzedBlock /
   `.block` 指令 data=ty_pl 回填）、insertInstAsIndex（Sema.zig:843）
3. **@zResume(frame) builtin 驱动**（读 index → 调 actor → 返回信号）——帧方法注入是
   二期，builtin 更简单
4. 端到端验证 hello_z（counter 例子：spawn → resume 三次 → done）

**Event 类型**：内建 `union(enum){ none, canceled }`；一期 z_yield 返回常量 `.none`
（普通恢复），hello_z 的 `if (ev == .canceled)` 可编译（false 分支）。

## 5. 调试技巧（沉淀）

- **gdb**：stage3 是 Debug 构建，崩溃有完整栈 + 符号：
  `gdb -batch -ex run -ex bt --args $Z build-exe examples/hello_z.zig -fno-emit-bin`
- **打点**：`std.debug.print` 直接在 Sema/AstGen 里打（Debug 构建生效）
- **最小复现递进**：min1（无参 z_spawn）→ min2（带参）→ min3（带 z_yield）
- **双编译器**：zig2（`build/zig2`，旧快照）vs stage3（最新）——对比行为差异定位回归
- **验证必须 emit + 运行**：`-fno-emit-bin` 只测 Sema 层，codegen 崩溃（坑 12 真身）
  必须 emit 才暴露

## 6. 常用 git 流程

```bash
git pull                                    # 回家先拉最新
# 改代码 → 构建 → 验证 → 提交：
git add -A && git commit -m "..." && git push origin master
```

## 7. 关键文档索引

| 文档 | 内容 |
|---|---|
| `docs/progress.md` | 全部坑（1–18）+ 进度 + **下一步实施方案（尾部）** |
| `docs/build-guide.md` | 构建指令（混合模式/LLVM 安装/WSL2 注意） |
| `docs/step3-plan.md` | 步骤 3 设计（§3.11 无 pass 方案） |
| `docs/archive/2026-08-13-design.md` | 总体设计（帧布局/执行模型） |
| `work/build.sh` / `build-fast.sh` | 全量 / 增量构建 |
