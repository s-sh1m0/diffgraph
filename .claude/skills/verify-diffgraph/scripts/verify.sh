#!/usr/bin/env bash
# verify-diffgraph のヘルパ。DiffGraph を隔離した compose プロジェクトで起動し、
# Bearer 認証（gh のトークン）で API とブラウザ UI を操作する。
#
#   verify.sh up                       起動して RUN_ID と BASE_URL を表示する
#   verify.sh doctor <RUN_ID>          このインスタンスを操作してよいか確認する（読み取りのみ）
#   verify.sh api <RUN_ID> <METHOD> <PATH> [JSON]   API を叩く（HTTP ステータスを最終行に出す）
#   verify.sh browser <RUN_ID> <journey.mjs> [args...]   Playwright でジャーニーを実行する
#   verify.sh logs <RUN_ID> [service]  コンテナログを表示する
#   verify.sh down <RUN_ID>            このランで起動したものだけを片付ける（証拠は残す）
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO="$(git -C "$SKILL_DIR" rev-parse --show-toplevel)"
ARTIFACTS_ROOT="$REPO/.verify-artifacts"
PW_IMAGE="mcr.microsoft.com/playwright:v1.63.0-noble"
PW_VERSION="1.63.0"
PW_VOLUME="diffgraph-verify-playwright"

die() { echo "verify: $*" >&2; exit 1; }

compose() {
  local run="$1"; shift
  docker compose -p "diffgraph-verify-$run" --project-directory "$REPO" \
    -f "$REPO/compose.yml" -f "$SKILL_DIR/compose.verify.yml" "$@"
}

need_run() {
  [[ -n "${1:-}" ]] || die "RUN_ID を指定してください"
  [[ -f "$ARTIFACTS_ROOT/$1/instance.env" ]] || die "RUN_ID $1 はこのスキルで起動されていません（$ARTIFACTS_ROOT/$1/instance.env がない）"
}

base_url() {
  local hostport
  hostport="$(compose "$1" port nginx 80 2>/dev/null)" || return 1
  [[ -n "$hostport" ]] || return 1
  echo "http://$hostport"
}

token() {
  gh auth token 2>/dev/null || die "gh auth token が取れません。ユーザーに 'gh auth login' を依頼してください"
}

# トークンを argv に載せないよう、curl の設定は標準入力から渡す。
authed_curl() {
  printf 'header = "Authorization: Bearer %s"\n' "$(token)" | curl --config - "$@"
}

cmd_up() {
  local run="${1:-$(date +%Y%m%d-%H%M%S)}"
  local dir="$ARTIFACTS_ROOT/$run"
  mkdir -p "$dir"
  echo "RUN_ID=$run" > "$dir/instance.env"
  echo "verify: building and starting diffgraph-verify-$run ..." >&2
  compose "$run" up -d --build nginx backend frontend >&2

  local url="" i
  for i in $(seq 1 180); do
    url="$(base_url "$run" || true)"
    if [[ -n "$url" ]] &&
      [[ "$(curl -s -o /dev/null -w '%{http_code}' "$url/auth/me")" == "401" ]] &&
      curl -sf "$url/" | grep -q '<div id="root">'; then
      echo "BASE_URL=$url" >> "$dir/instance.env"
      echo "RUN_ID=$run"
      echo "BASE_URL=$url"
      return 0
    fi
    sleep 2
  done
  compose "$run" logs --tail 40 backend frontend >&2 || true
  die "起動待ちがタイムアウトしました（backend が /auth/me に 401 を返し、Vite が index.html を返す状態にならない）"
}

cmd_doctor() {
  need_run "${1:-}"
  local run="$1" url ok=1
  url="$(base_url "$run")" || die "nginx のポートが取れません。コンテナが落ちています: verify.sh logs $run"
  echo "project:   diffgraph-verify-$run"
  echo "base_url:  $url"
  echo "commit:    $(git -C "$REPO" rev-parse --short HEAD)$(git -C "$REPO" diff --quiet HEAD -- backend frontend || echo ' (+ 未コミットの変更)')"
  compose "$run" ps --format '{{.Service}}: {{.State}}' | sed 's/^/service:   /'
  local unauth me
  unauth="$(curl -s -o /dev/null -w '%{http_code}' "$url/auth/me")"
  echo "anon /auth/me:   $unauth (期待値 401)"
  [[ "$unauth" == "401" ]] || ok=0
  me="$(authed_curl -s "$url/auth/me")"
  echo "bearer /auth/me: $me"
  [[ "$me" == *'"login"'* ]] || ok=0
  if curl -sf "$url/" | grep -q '<div id="root">'; then echo "frontend:  ok"; else echo "frontend:  NG"; ok=0; fi
  [[ $ok == 1 ]] || die "doctor 失敗。このインスタンスは操作しないでください"
  echo "doctor: ok"
}

cmd_api() {
  need_run "${1:-}"
  local run="$1" method="${2:?METHOD}" path="${3:?PATH}" body="${4:-}" url
  url="$(base_url "$run")"
  local args=(-s -X "$method" -H 'Accept: application/json' --compressed -w '\nHTTP %{http_code}\n')
  [[ -n "$body" ]] && args+=(-H 'Content-Type: application/json' -d "$body")
  authed_curl "${args[@]}" "$url$path"
}

ensure_playwright() {
  if ! docker run --rm -v "$PW_VOLUME:/pw/node_modules" "$PW_IMAGE" \
    test -f /pw/node_modules/playwright/package.json 2>/dev/null; then
    echo "verify: installing playwright@$PW_VERSION into volume $PW_VOLUME ..." >&2
    docker run --rm -v "$PW_VOLUME:/pw/node_modules" -w /pw "$PW_IMAGE" \
      sh -c "npm init -y >/dev/null && npm install --no-audit --no-fund playwright@$PW_VERSION >/dev/null && chmod -R a+rX /pw/node_modules" >&2
  fi
}

cmd_browser() {
  need_run "${1:-}"
  local run="$1" journey="${2:?journey.mjs}"; shift 2
  local url out name
  url="$(base_url "$run")"
  [[ -f "$SKILL_DIR/scripts/$journey" ]] || die "ジャーニー $SKILL_DIR/scripts/$journey がありません"
  name="$(basename "$journey" .mjs)"
  out="$ARTIFACTS_ROOT/$run/$name"
  # 同じ RUN_ID で同じジャーニーを再実行したら、前回の証拠と混ざらないよう作り直す
  rm -rf "$out" && mkdir -p "$out"
  ensure_playwright
  GH_TOKEN="$(token)" docker run --rm --network host --ipc host \
    --user "$(id -u):$(id -g)" -e HOME=/tmp \
    -e GH_TOKEN -e BASE_URL="$url" -e OUT_DIR=/out \
    -v "$PW_VOLUME:/pw/node_modules:ro" \
    -v "$SKILL_DIR/scripts:/pw/scripts:ro" \
    -v "$out:/out" \
    -w /pw "$PW_IMAGE" node "/pw/scripts/$journey" "$@"
  echo "verify: artifacts -> $out" >&2
}

cmd_logs() {
  need_run "${1:-}"
  compose "$1" logs --tail "${TAIL:-200}" "${@:2}"
}

cmd_down() {
  need_run "${1:-}"
  local run="$1"
  compose "$run" logs --no-color > "$ARTIFACTS_ROOT/$run/compose.log" 2>&1 || true
  compose "$run" down -v --rmi local --remove-orphans >&2
  echo "verify: stopped diffgraph-verify-$run. evidence kept in $ARTIFACTS_ROOT/$run" >&2
}

case "${1:-}" in
  up) shift; cmd_up "$@" ;;
  doctor) shift; cmd_doctor "$@" ;;
  api) shift; cmd_api "$@" ;;
  browser) shift; cmd_browser "$@" ;;
  logs) shift; cmd_logs "$@" ;;
  down) shift; cmd_down "$@" ;;
  *) sed -n '2,11p' "$0"; exit 2 ;;
esac
