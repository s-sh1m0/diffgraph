# ログインと保護ページ

DiffGraph は GitHub OAuth でログインする。未ログインのユーザーが `/analyze` や `/analysis/<jobId>` を開くと `/login` に送られ、「GitHub でログイン」から GitHub の認可画面に進む。ログイン後はヘッダにユーザー名と「ログアウト」が出る。VS Code 拡張や API クライアントは、Cookie の代わりに GitHub トークンを Bearer で送る。

## Sub-features

- `auth-guard`: 未ログインで保護ページを開くと `/login` にリダイレクトされる（戻り先を state に持つ）
- `auth-login-link`: 「GitHub でログイン」とランディングの「ログイン」が `/auth/github` を指し、そこから GitHub の認可 URL に 302 で飛ぶ
- `auth-bearer`: `Authorization: Bearer <GitHub トークン>` で `/auth/me` と `/api/*` が通る
- `auth-me`: ログイン中は、ヘッダ（`/analyze`）や PRMetaBar（`/analysis/*`）にログイン名が出る
- `auth-logout`: 「ログアウト」で `POST /auth/logout` を送り、`/login` に戻る

## How to get to it (user POV)

- 未ログインで `/analyze` か `/analysis/<jobId>` を開く
- `/` ランディングのナビの「ログイン」、`/login` の「GitHub でログイン」
- ログイン後の各画面右上の「ログアウト」
- API クライアント: Bearer ヘッダ

## Driving it with verify.sh

Preconditions:

- `verify.sh doctor <RUN_ID>` が `doctor: ok`

- **未ログインのリダイレクトと OAuth への遷移。** `verify.sh browser <RUN_ID> auth-guard.mjs` を実行する。`steps.log` に次が出る: `/analyze` から `/login` への遷移、`/auth/me` が 401、「GitHub でログイン」の `href` が `/auth/github`、`GET /auth/github` が 302 で `https://github.com/login/oauth/authorize?client_id=verify-dummy...` に飛ぶ、ランディングのナビに「ログイン」がある。`01-login.png` と `02-landing-guest.png`
- **Bearer。** `verify.sh doctor <RUN_ID>` の `bearer /auth/me:` 行が `{"login":"<gh のユーザー>"}`。API では `verify.sh api <RUN_ID> GET /auth/me` が `HTTP 200`
- **ログイン名の表示。** `analyze-pr.mjs` の `03-graph.aria.txt` の banner に、ログイン名と `button "ログアウト"` が出る
- **ログアウト。** Bearer の注入はブラウザコンテキストの全 `/auth/` リクエストに効くので、「ログアウト」の後も `/auth/me` は 200 を返し続けるはず。`/login` への遷移だけを確かめる（ジャーニー化しておらず未実行）。Cookie セッションが消えることは、このスキルでは検証できない

## Gotchas

- 本物の OAuth ログイン（GitHub の同意画面 → `/auth/github/callback` → `sid` Cookie）は、人間の GitHub 操作と、コールバック URL を登録した OAuth App が要る。検証インスタンスの OAuth の値はダミーなので通らない。コールバックやセッションまわりを変えたときは、PR の Test plan に「開発環境（`docker compose up`）で実際にログインする」と書き、ユーザーに確認してもらう
- 未ログインでランディングや `/login` を開くと、`/auth/me` の 401 がコンソールに `Failed to load resource: ... 401` として出る。正常な挙動
- `/analyze` は、認証の確認中（`/auth/me` の応答待ち）は「読み込み中…」を出す。リダイレクトはその後なので、`waitForURL(/\/login$/)` で待つ
- Bearer の検証結果は backend が 10 分キャッシュする。トークンを失効させた直後でも、しばらくは通る
