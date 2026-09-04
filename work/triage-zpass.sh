#!/bin/bash
# 16探针分诊：期望分三类 PASS(链接成功)/TODO(LLVM todo)/REJ(编译拒绝)
cd /home/zfl9/zig-co
for f in tests-probe/zpass/*.zig; do
  b=$(basename $f .zig)
  timeout 120 ./zig build-exe -fllvm $f -femit-bin=work/tmp/tg-$b > work/log/triage-$b.log 2>&1
  rc=$?
  sig=$(grep -v "z-tmp codegen" work/log/triage-$b.log | grep -oE "TODO \(LLVM\)[^']*|error:[^']*" | head -1)
  echo "$b rc=$rc ${sig:0:70}"
done
