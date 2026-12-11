#!/usr/bin/env bash
# Harmony 验证一键入口：全量测试 + release 构建。任一步失败即非 0 退出。
# 在仓库任意位置执行均可（通过 git 定位仓库根）。
# 默认全量重编 + no-daemon，避免缓存/守护进程导致假绿。
set -u

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)"
if [ -z "$ROOT" ]; then
  echo "verify.sh: cannot find git toplevel" >&2
  exit 1
fi

# 与 run_tests.sh 使用同一套 DevEco 环境，避免测试/构建指向不同 SDK。
DEVECO="/Applications/DevEco-Studio.app/Contents"
export DEVECO_SDK_HOME="$DEVECO/sdk"
export NODE_HOME="$DEVECO/tools/node"
export PATH="$NODE_HOME/bin:$PATH"
NODE="$NODE_HOME/bin/node"
HVIGOR="$DEVECO/tools/hvigor/bin/hvigorw.js"

echo "========== [1/2] tests =========="
"$ROOT/run_tests.sh"
TEST_CODE=$?
if [ $TEST_CODE -ne 0 ]; then
  echo "verify.sh: TESTS FAILED (exit $TEST_CODE)" >&2
  exit $TEST_CODE
fi

echo "========== [2/2] release build =========="
(cd "$ROOT/harmony" && "$NODE" "$HVIGOR" --no-daemon --mode module -p product=default \
  -p buildMode=release assembleHap --analyze=normal --parallel)
BUILD_CODE=$?
if [ $BUILD_CODE -ne 0 ]; then
  echo "verify.sh: BUILD FAILED (exit $BUILD_CODE)" >&2
  exit $BUILD_CODE
fi

echo "verify.sh: VERIFIED (tests + release build)"
exit 0
