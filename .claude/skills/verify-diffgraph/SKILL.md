---
name: verify-diffgraph
description: DiffGraph の Web アプリ（React UI + Go API）を隔離した compose プロジェクトで起動し、Playwright と Bearer 認証でユーザーと同じ操作をして、変更が実際に動くことをスクリーンショット・ARIA スナップショット・API 応答で証明する。UI / API / 解析結果に影響する変更の動作確認、PR の Test plan の裏付け、「実機で動くか確かめて」と言われたときに使う。
---

# verify-diffgraph

DiffGraph（Go PR を依存グラフのクラスタに分けて見せるレビュー支援ツール）を、開発中の環境と衝突しない別インスタンスで起動して操作する。

- 主な操作面: ブラウザ UI（`/` ランディング → `/analyze` PR 入力 → `/analysis/:jobId` 進捗とグラフ）
- 副次の操作面: REST API（`/api/analyze`, `/api/jobs/:id`, `/api/graph/:jobId`, `/api/diff/:jobId`, `/auth/*`）
- 対象外: VS Code 拡張（`extension/`）。webview は VS Code 内でしか動かないので、このスキルでは操作できない

機能ごとの手順は [`features/README.md`](features/README.md) にある。操作する前に、該当する機能のファイルを読むこと。

## 仕組みと前提

- すべての操作は `scripts/verify.sh` から行う。`RUN_ID` ごとに compose プロジェクト `diffgraph-verify-<RUN_ID>` を作り、`compose.yml` に [`compose.verify.yml`](compose.verify.yml) を重ねて起動する
  - nginx は `127.0.0.1` のエフェメラルポートに公開する。ポート 80 の開発環境や 20080 の本番構成とはぶつからない
  - DB はコンテナ内の `/tmp/diffgraph-verify.db` を使い、`./data` の DB には触れない。`.env` も読まず、OAuth App の値はダミーを使う
  - frontend は `./frontend` を bind mount する（作業ツリーのまま動く）。backend は起動時に作業ツリーからイメージをビルドする。どちらも未コミットの変更を含めた現在のコードを検証することになる
- 認証は GitHub OAuth を通さない。ホストの `gh auth token` を `Authorization: Bearer` で送る（VS Code 拡張と同じ経路。`backend/internal/api/middleware.go` の `RequireAuth`）。ブラウザでは、同一オリジンの `/api/` と `/auth/` にだけヘッダを付ける（`scripts/lib.mjs`）。CDN や GitHub には送らない
- 必要なもの: Docker（compose v2.24 以上。`!override` / `!reset` を使う）、`gh auth status` がログイン済みであること、GitHub と jsdelivr（Monaco の読み込み元）に届くネットワーク
- 既存のコンテナ（`u-22_procon-*` や `diffgraph-*`）はユーザーのものなので操作しない。自分で `up` した `RUN_ID` だけを相手にする

## Launch

```bash
.claude/skills/verify-diffgraph/scripts/verify.sh up            # RUN_ID は日時から自動で決まる
# 出力（stdout の最後の 2 行）:
# RUN_ID=20261213-002104
# BASE_URL=http://127.0.0.1:32768
```

- 初回はイメージのビルドがあるので 1〜3 分かかる。2 回目以降はキャッシュが効く
- `up` は次の 2 つがそろうまで最大 6 分待ち、そろったら返る: nginx 経由の `/auth/me` が backend から 401 を返す（air の `go build` が終わって API が待ち受けている）、`/` が Vite の `index.html`（`<div id="root">`）を返す。タイムアウトしたら backend / frontend のログ末尾を出して失敗する
- 以降のコマンドには、この `RUN_ID` を渡す

## Doctor

何かおかしいと感じたら、まず実行する。読み取りだけを行う。

```bash
.claude/skills/verify-diffgraph/scripts/verify.sh doctor <RUN_ID>
```

`doctor: ok` が出れば操作してよい。以下を確認している:

- 3 サービス（nginx / backend / frontend）が running
- 匿名の `/auth/me` が 401 を返す
- Bearer 付きの `/auth/me` が `{"login":"<GitHub ユーザー>"}` を返す
- `/` が SPA を返す
- 検証対象のコミットと、未コミット変更の有無（backend / frontend）

失敗したら `verify.sh logs <RUN_ID> backend` で原因を見る。直せないときは `down` してから `up` し直す。

## Drive

### ブラウザ（Playwright）

```bash
.claude/skills/verify-diffgraph/scripts/verify.sh browser <RUN_ID> <journey.mjs> [args...]
```

- `mcr.microsoft.com/playwright:v1.63.0-noble` コンテナを `--network host` で起動し、`scripts/<journey.mjs>` を実行する。playwright パッケージは初回だけ docker volume `diffgraph-verify-playwright` にインストールする
- 既存のジャーニー:
  - `analyze-pr.mjs [PR_URL] [analyze|landing]`: PR を投入してグラフ表示まで進める。`job.json` に `job_id` を書く
  - `graph-explore.mjs <JOB_ID>`: 表示 / クラスタの切り替え、変更ノードの巡回、検索、詳細パネルの diff 表示、パネルを閉じる操作
  - `auth-guard.mjs`: 未ログインでの保護ページのリダイレクトと、OAuth 認可 URL への遷移
- 新しいジャーニーは `scripts/` に `.mjs` で置き、`lib.mjs` の `run` / `step` / `capture` / `expect` / `writeJson` を使う。`run(fn, { authed: false })` にすると未ログインで開く
- 要素の取り方は、UI の文言・ARIA ラベル・placeholder を使う（例: `getByRole('button', { name: '次の変更ノード' })`、`getByPlaceholder('https://github.com/owner/repo/pull/123')`）。座標や DOM の順番に頼らない。具体的なハンドルは各機能ファイルに書いてある

### API

```bash
.claude/skills/verify-diffgraph/scripts/verify.sh api <RUN_ID> POST /api/analyze '{"pr_url":"https://github.com/google/uuid/pull/172"}'
.claude/skills/verify-diffgraph/scripts/verify.sh api <RUN_ID> GET /api/jobs/<JOB_ID>
.claude/skills/verify-diffgraph/scripts/verify.sh api <RUN_ID> GET '/api/graph/<JOB_ID>?cluster=package'
.claude/skills/verify-diffgraph/scripts/verify.sh api <RUN_ID> GET /api/diff/<JOB_ID>
```

最終行に `HTTP <status>` が出る。トークンは argv に載せず、curl の `--config -` で渡している。

### 標準の題材

`https://github.com/google/uuid/pull/172`（feat: Generate V6 from custom time）を使う。依存がなく、解析は 10 秒前後で終わる。2 クラスタ・10 ノード・変更ノード 5 個で、追加関数 `NewV6WithTime` と `generateV6` を含む。変更が大きな PR にしか現れないとき（レイヤ違反の警告や interface メソッドの展開など）は、その性質を持つ PR を別に選び、なぜその PR かを証拠に書く。

## Evidence

- 保存先: `<repo>/.verify-artifacts/<RUN_ID>/<journey名>/`（`.gitignore` 済み）。同じ RUN_ID で同じジャーニーを再実行すると、そのディレクトリは作り直される
  - `steps.log`: 操作と確認（`ok:` 行）の時系列。最後の行が `RESULT: PASS` か `RESULT: FAIL ...`
  - `NN-<name>.png` と `NN-<name>.aria.txt`: 操作後の画面と、そのアクセシビリティツリー
  - `job.json` / `job-status.json` / `target.json`: 画面と突き合わせたサーバ側の状態
  - `failure.png`: 失敗した時点の画面
  - `compose.log`: `down` のときに保存するコンテナログ
- 証明の基準:
  - ユーザーと同じ経路で操作する。フォームに URL を入れてボタンを押し、グラフのボタンを押す。内部の setter や React state を直接いじらない
  - 操作と、その結果の状態の両方を残す。最後の画面だけでは足りない
  - 画面の表示に加えて、サーバ側の状態も確かめる（`/api/jobs/:id` が `done` になっている、`/api/graph` のノードが画面と一致する、など）
  - `steps.log` に出た `console errors` は結果と一緒に報告する。既知のものは各機能ファイルの Gotchas に書いてある
  - モックは使わない。GitHub API と git clone は本物に当たる

## Cleanup

```bash
.claude/skills/verify-diffgraph/scripts/verify.sh down <RUN_ID>
```

- その `RUN_ID` のコンテナ・ネットワーク・ボリューム（Go のキャッシュ）・ローカルイメージだけを消す。プロセス名で kill しない
- `.verify-artifacts/<RUN_ID>/` の証拠は消さない。`down` の前にログを `compose.log` に保存する
- 失敗した試行の後も必ず `down` する。放置するとエフェメラルポートとメモリ（backend は最大 5 GB）を握ったままになる
- 共有の `diffgraph-verify-playwright` ボリュームは残す（次回のインストールを省くため）。消すなら `docker volume rm diffgraph-verify-playwright`

## Helpers

| ファイル | 役割 |
|---|---|
| `scripts/verify.sh` | `up` / `doctor` / `api` / `browser` / `logs` / `down`。引数なしで実行すると使い方を表示する |
| `scripts/lib.mjs` | ジャーニー共通処理（Bearer の注入、証拠の保存、PASS / FAIL の判定） |
| `scripts/*.mjs`（lib 以外） | 機能ごとのジャーニー |
| `compose.verify.yml` | 隔離用の compose override |
