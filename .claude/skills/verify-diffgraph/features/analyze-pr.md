# PR を解析する

ユーザーは GitHub の PR URL を貼り付けて「解析を開始」を押す。進捗画面で 5 つのフェーズ（クローン → AST 解析 → 差分との突き合わせ → クラスタ分類 → 可視化）が進み、終わるとその PR の依存グラフが表示される。解析できない PR では、原因別のエラーが表示される。

## Sub-features

- `analyze-validate`: GitHub PR 以外の URL では「解析を開始」が押せず、エラー文が出る
- `analyze-preview`: 有効な URL を入れると、リポジトリと PR 番号のプレビューが出る
- `analyze-submit`: 送信すると `/analysis/<jobId>` に遷移する
- `analyze-progress`: 解析中は「解析中…」と 5 ステップの進捗が出る
- `analyze-done`: 完了すると PRMetaBar（タイトル、`owner/repo #N`、`head → base`）とグラフが出る
- `analyze-error`: 失敗すると「解析に失敗しました」と、原因別の文言、「別の PR を試す」が出る

## How to get to it (user POV)

- ログイン後の `/analyze`（「解析するプルリクエストを指定」）のフォーム
- ログイン後の `/` ランディングのヒーローにあるフォーム（`Step 1 / 2 · PR URL`）
- API: `POST /api/analyze` に `{"pr_url": "..."}` を送る（VS Code 拡張が使う経路）

## Driving it with verify.sh

Preconditions:

- `verify.sh doctor <RUN_ID>` が `doctor: ok`
- GitHub API と github.com への clone が通るネットワーク

- **フォームからの一連の流れ。** `verify.sh browser <RUN_ID> analyze-pr.mjs` を実行する（既定は `/analyze`、PR は google/uuid#172）。`steps.log` に次が出る: 無効な URL でボタンが disabled、有効な URL で enabled、`/analysis/<jobId>` に遷移、`.react-flow__node` が 1 個以上、`GET /api/jobs/<jobId>` が `done`。`01-form-valid.png` にプレビュー（`google/uuid`、`#172`）が、`03-graph.png` に PRMetaBar の `google/uuid #172 · master → master` が写る
- **ランディングから入る。** `verify.sh browser <RUN_ID> analyze-pr.mjs https://github.com/google/uuid/pull/172 landing` を実行する。結果は上と同じ。ランディングのフォームではボタン名が `解析を開始 →` になる
- **別の PR を解析する。** 第 1 引数に PR URL を渡す。完了の判定は PRMetaBar の `owner/repo #N` で行い、待ち時間の上限は 10 分
- **API から入る。** `verify.sh api <RUN_ID> POST /api/analyze '{"pr_url":"https://github.com/google/uuid/pull/172"}'` を実行すると `HTTP 200` と `{"job_id":"...","status":"pending"|"done"...}` が返る。`verify.sh api <RUN_ID> GET /api/jobs/<job_id>` を `status` が `done` か `error` になるまで繰り返す
- **進捗画面を撮る。** 解析が速いと進捗画面は一瞬で消える。`analyze-pr.mjs` は「解析中…」が見えたときだけ `02-progress.png` を撮る。進捗表示の変更を検証するときは、解析に時間がかかる PR を使う
- **失敗の表示。** Go 以外のリポジトリの PR を `analyze-pr.mjs` に渡す。「解析に失敗しました」と「Go コードを含む PR ではありません。…」が出て、`03-error.png` を撮ったうえで FAIL 扱いで終わる。失敗の表示を確かめるのが目的なら、`steps.log` の `analysis error:` の文言を証拠にする

## Gotchas

- 同じ PR を同じコミットで解析し直すと、キャッシュ済みの解析が再利用されて即 `done` になることがある。進捗のフェーズ遷移は見えない
- 進捗画面で表示しているのは backend の `phase` で、時間で進めているわけではない。`clone` の前（キュー待ち）は、5 ステップとも pending になる
- `analyze-validate` は、クライアント側の URL パーサ（`github.com/<owner>/<repo>/pull/<n>`）の判定。サーバ側のパース（`POST /api/analyze` が 400 を返す）とは別物なので、サーバの検証を変えたら API 経路で確かめる
- private リポジトリの PR は、`gh` のトークンに repo スコープがあれば解析できる。題材には公開リポジトリを使う
- 大規模リポジトリでは backend が `mem_limit: 5g` に当たって落ちることがある。`verify.sh logs <RUN_ID> backend` で OOM かどうかを確かめる
