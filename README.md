# zig-co: A Zig fork with stackless coroutine support

`zig-co` 是官方 Zig 的 fork，核心定位：

- 给 Zig 添加高性能的 stackless coroutine 原语，以及 `for` 迭代器协议等语言扩展。
- 与同版本官方 Zig 保持兼容，现有 Zig 代码和项目可以直接使用 `zig-co` 编译和构建。

当前基于 Zig 0.15.2，后续随上游版本演进持续更新。

## 扩展内容

### 核心协程扩展

- `zfn`：可挂起函数，函数内可使用 `@yield`、`@task()`、`zcall`、`zfor`。
- `zcall`：调用一个 `zfn`，child frame 内联在 caller frame 内。
- `@yield`：挂起当前 `zfn` 并让出控制权，由 `@resume` 或 `@cancel` 恢复执行。
- `@spawn`、`@resume`、`@cancel`：协程任务的创建、恢复与取消。
- `@Task`、`@task`：协程任务头类型、当前协程任务句柄。
- `ZContext`：协程契约与任务上下文声明。

### 其他语言扩展

- `for (iter) |item|`：实现 `fn next() ?T` 的对象可直接用于 `for` 循环，现有迭代器代码可直接迁移。
- `zfor (iter) |item|`：驱动 `next` 为 `zfn` 的迭代器，迭代过程中可挂起；相比传统“生成器”更加轻量。
- builtin 的值操作数形式：`@sizeOf(value)`、`@FieldType(value, "field")` 等按值的静态类型查询。
- `@import("this")` 与 `@embedFile("this")`：获取当前文件所属 module 的根 namespace、源文件内容。

## 与上游的差异

- Zig 上游的自研后端被移除，只保留 LLVM (codegen) 与 LLD (linker) 后端。
- `zig build` 默认输出完整构建摘要（可通过 CLI 选项覆盖）；上游默认仅输出失败项。
- `zig version` 携带 `+co.<source_fingerprint>` 元数据，标识 fork 构建并隔离缓存。
- `this` 是保留的导入名（与 `std`、`root`、`builtin` 一致），不能作为 `--dep` 的导入名。
- `resume` 与 `suspend` 恢复为普通标识符；这两个关键字来自旧版 async 语法，预计不会对现有 Zig 代码产生影响。

## 快速开始

```sh
./work/build.sh              # 构建编译器（环境准备见 docs/build-guide.md）
./work/run-tests.sh          # 运行正例语料
./work/run-reject.sh         # 运行期望拒绝矩阵
./work/run-shape.sh          # 运行形状矩阵（合法程序组合）
./work/run-unit.sh           # 运行编译器源码的单元测试
./work/gates.sh              # 运行结构 gate（源码形状、文档锚点、lockstep、构建配置等）
```

## 更多文档

- `docs/event-loop-example.md`：事件循环库与业务应用的完整示例。
- `docs/z-guide.md`：协程使用指南，覆盖语法、原语与编译期拒绝。
- `docs/z-spec.md`：协程规范与 ABI 定义。
- `docs/build-guide.md`：构建环境说明。
- `docs/README.md`：全部文档与索引。
