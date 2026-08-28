# tests-probe —— 探针暂存区（版本控制）

> 探针 = 未定性的刁钻构造式最小复现。**不转正不落账，清空是本目录的
> 常态**（当前为空）。

## 分拣流程（V73.5 定稿）

```bash
./work/run-probe.sh -j8            # 四态矩阵：PASS / REJECT / CRASH / RUNFAIL
./work/run-probe.sh -j8 keyword    # 子集（文件名子串匹配）
```

| 判定 | 含义 | 去向 |
|---|---|---|
| PASS | 编译+运行成功（断言在探针内部） | 转正 `tests/`（语义命名） |
| REJECT | 编译期优雅拒绝 | 语义正确拒绝 → `tests-fail/`（// error: 注解）；守卫过严 → 修 |
| CRASH | 编译器 panic/SIGABRT | `tests-bug/`（症状+初判注释） |
| RUNFAIL | 运行失败/超时/断言失败 | 错值或运行期崩 → `tests-bug/` |

探针模板：`const std` + z_fn（跨 @yield 的刁钻构造式）+ main 断言
（`if (got != WANT) return error.SnapshotViolation`）——PASS 即自带
转正断言。

## 历史

- V73.5 首批 14 探针：9 PASS（vector/zip-for/memcpy/constcast/call-mod/
  packed-union/fp-call/@field/@setRuntimeSafety 全正常，转正 tests/）、
  1 REJECT（packed 位字段 → tests-fail）、4 bug（panic ×3 + 段错误 ×1
  → tests-bug/）。结论：常用刁钻构造式覆盖面显著扩展，且守卫未误伤
  任何正常构造式；4 个新 bug 待修。
