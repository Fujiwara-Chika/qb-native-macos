#!/bin/bash
# 启动 btengined + 界面。Ctrl-C 退出时把引擎一起关掉。
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
ENGINE_DIR="$ROOT/engine"
BIN="$ENGINE_DIR/target/release/btengined"
PORT="${BTENGINE_PORT:-8765}"

if [ ! -x "$BIN" ]; then
  echo "==> 编译引擎（首次会比较慢）"
  (cd "$ENGINE_DIR" && cargo build --release)
fi

started=0
if ! curl -s --max-time 1 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
  echo "==> 启动引擎 http://127.0.0.1:$PORT"
  (cd "$ENGINE_DIR" && "$BIN" >/tmp/btengined.log 2>&1 &)
  started=1
  for _ in $(seq 1 40); do
    curl -s --max-time 1 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1 && break
    sleep 0.25
  done
fi

cleanup() {
  if [ "$started" = "1" ]; then
    echo "==> 关闭引擎"
    pkill -f "target/release/btengined" 2>/dev/null || true
  fi
}
trap cleanup EXIT INT TERM

if [ ! -d build/BTUIProbe.app ]; then
  echo "==> 编译界面"
  ./build.sh release
fi

echo "==> 打开界面（引擎日志：/tmp/btengined.log）"
./build/BTUIProbe.app/Contents/MacOS/BTUIProbe
