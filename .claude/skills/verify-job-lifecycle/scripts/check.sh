#!/usr/bin/env bash
# 解析ジョブのライフサイクルモデル（spec/JobLifecycle.tla）を TLC で検査し、結果を baseline と比べる。
#
#   check.sh            Safety と Progress の両方を検査する
#   check.sh Safety     指定した設定だけ検査する
#
# 出力: 設定ごとに "Safety: PASS" / "Progress: FAIL Quiescent" の 1 行。
# TLC の全出力（反例を含む）は <repo>/.verify-artifacts/formal/<日時>/<設定>.out に残る。
# 結果がすべて spec/baseline.txt と一致すれば exit 0、違えば exit 1。
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO="$(git -C "$SKILL_DIR" rev-parse --show-toplevel)"
SPEC_DIR="$SKILL_DIR/spec"
TLA_VERSION="1.8.0"
TLA_SHA256="f2f243b0a8207e164e7291ef14d0c1fae7be9c7ff00f3b613a72fc407ac4e22a"
JAR="${XDG_CACHE_HOME:-$HOME/.cache}/diffgraph-tla/tla2tools-$TLA_VERSION.jar"
JAVA_IMAGE="eclipse-temurin:21-jre"
OUT="$REPO/.verify-artifacts/formal/$(date +%Y%m%d-%H%M%S)"

if [[ ! -f "$JAR" ]]; then
  mkdir -p "$(dirname "$JAR")"
  echo "check: downloading tla2tools $TLA_VERSION ..." >&2
  curl -sSL -o "$JAR.tmp" "https://github.com/tlaplus/tlaplus/releases/download/v$TLA_VERSION/tla2tools.jar"
  mv "$JAR.tmp" "$JAR"
fi
echo "$TLA_SHA256  $JAR" | sha256sum -c --quiet - || { echo "check: $JAR の sha256 が一致しません" >&2; exit 2; }

configs=("$@")
[[ ${#configs[@]} -gt 0 ]] || configs=(Safety Progress)
mkdir -p "$OUT"

status=0
for cfg in "${configs[@]}"; do
  # -deadlock: 全ジョブが終わって何も起きない状態は正常な終端なので、デッドロック扱いしない
  docker run --rm --user "$(id -u):$(id -g)" \
    -v "$SPEC_DIR:/spec:ro" -v "$JAR:/tla2tools.jar:ro" -w /spec "$JAVA_IMAGE" \
    java -XX:+UseParallelGC -cp /tla2tools.jar tlc2.TLC \
    -config "$cfg.cfg" -deadlock -workers auto -noGenerateSpecTE -metadir /tmp/tlc \
    JobLifecycle.tla > "$OUT/$cfg.out" 2>&1 || true

  if grep -q '^Model checking completed. No error has been found.' "$OUT/$cfg.out"; then
    result="PASS"
  elif name="$(sed -n 's/^Error: Invariant \(.*\) is violated.*/\1/p' "$OUT/$cfg.out" | head -1)" && [[ -n "$name" ]]; then
    result="FAIL $name"
  elif name="$(sed -n 's/^Error: Action property \(.*\) is violated.*/\1/p' "$OUT/$cfg.out" | head -1)" && [[ -n "$name" ]]; then
    result="FAIL $name"
  elif grep -q '^Error: Temporal properties were violated' "$OUT/$cfg.out"; then
    result="FAIL temporal"
  else
    result="ERROR (モデルの構文・意味エラー。$OUT/$cfg.out を読むこと)"
  fi

  expected="$(sed -n "s/^$cfg: //p" "$SPEC_DIR/baseline.txt")"
  if [[ "$result" == "$expected" ]]; then
    echo "$cfg: $result (baseline どおり)"
  else
    echo "$cfg: $result (baseline: ${expected:-なし}) <-- 変化"
    status=1
  fi
done
echo "check: TLC の出力 -> $OUT" >&2
exit $status
