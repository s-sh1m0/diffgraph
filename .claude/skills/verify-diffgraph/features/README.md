# DiffGraph 検証マップ

DiffGraph の、ユーザーから見える振る舞いを検証するための正本。操作する前にこの索引を読み、該当する機能ファイルを手順として使う。

## 共通の前提

- `verify.sh up` で起動したインスタンスに対して、`verify.sh doctor <RUN_ID>` が `doctor: ok` を返していること
- 認証はホストの `gh auth token` を使う Bearer。ログインユーザーは `gh` のアカウントになる
- 題材 PR は `https://github.com/google/uuid/pull/172`。公開リポジトリで、解析は 10 秒前後で終わる
- このスキルが `up` していないインスタンス（ポート 80 の開発環境、20080 の `u-22_procon`）は操作しない

## 操作の決まり

- 各手順は、ログイン済みで新しいページを開いた状態から始める。前提が違う場合は手順に書く
- 要素は、UI の文言・`aria-label`・placeholder・`aria-pressed` で取る。React Flow のノードとエッジは `.react-flow__node` と、エッジの ARIA 名 `Edge from <id> to <id>` で数える
- ブラウザ操作は `verify.sh browser <RUN_ID> <journey>.mjs` で行い、API は `verify.sh api <RUN_ID> ...` で叩く
- 解析ジョブは DB に残るが、`down` でインスタンスごと消えるので後始末は要らない。証拠は残る

## 証明と、未検証の報告

- 操作と、その結果の状態の両方を残す（`steps.log` の `ok:` 行と、`NN-*.png` / `NN-*.aria.txt`）
- 画面の表示と、API の状態（`/api/jobs/:id`、`/api/graph/:jobId`）を突き合わせる
- 証拠には機能 ID と入口を書く（例: `analyze-submit` を `/analyze` から）
- 届かなかった入口は、試したコマンドと、満たせなかった前提を添えて報告する。別の入口で通ったことを、その入口の検証済みとして報告しない

## 機能ファイルの形

各ファイルは H1 のタイトルと、ユーザーから見た振る舞いを書いた 1 段落で始め、続けて次の 4 つの H2 をこの順で置く。

1. `Sub-features`: 短い ID と、1 行の振る舞い
2. `How to get to it (user POV)`: ユーザーが入る経路をすべて
3. `Driving it with verify.sh`: `Preconditions:` で始め、操作・コマンド・観測できる結果を組にした箇条書き
4. `Gotchas`: 検証を無駄にしたり無効にしたりする罠

実装の詳細は書かない。書くのは、ユーザーの経路・安定したハンドル・必要な状態・コマンド・観測できる証拠だけ。

## 機能

- [PR を解析する](./analyze-pr.md): URL の検証、解析の開始、進捗画面、完了後のグラフ表示、失敗の表示
- [グラフを操作する](./graph-view.md): 表示とクラスタの切り替え、展開と折畳、変更ノードの巡回、関数の検索
- [関数の詳細と diff](./function-details.md): ノードを選んだときの詳細パネル、Monaco の diff、GitHub へのリンク、閉じる操作
- [ログインと保護ページ](./auth.md): 未ログインのリダイレクト、OAuth への遷移、ログアウト
