# 関数の詳細と diff

グラフで関数ノードを選ぶと、右側に「詳細」パネルが開く。パネルには、クラスタ名・`changed` / `interface` のバッジ・関数名・パッケージ・`ファイル:行` と、GitHub の該当行へのリンクが出る。そのファイルが PR で変更されていれば、Monaco の diff エディタが関数の定義行までスクロールした状態で表示される。「閉じる」でパネルが消える。

## Sub-features

- `details-open`: ノードのクリック・検索・変更ノード巡回のどれでも、そのノードの詳細パネルが開く
- `details-meta`: クラスタのバッジ、`changed` / `interface` のバッジ、関数名、パッケージ、`ファイル:行`
- `details-github`: 「GitHub」リンク（title「GitHub で該当行を開く」）が head / base の該当行を指す
- `details-diff`: Monaco の diff で、ステータスのラベル（Added / Modified / Removed / Renamed）とファイルパス、定義行へのスクロール、挿入・削除の装飾
- `details-nodiff`: 変更のないファイルの関数では「このファイルに変更はありません」
- `details-close`: 「閉じる」で選択を外し、パネルを閉じる（グラフの空白クリックでも閉じる実装だが未検証）

## How to get to it (user POV)

- `/analysis/<jobId>` で関数ノードをクリックする
- 「関数・パッケージを検索」で関数を選ぶ
- 「次の変更ノード」「前の変更ノード」を押す
- VS Code 拡張では、パネル内に diff を出さず、「エディタで diff を開く」になる（このスキルでは操作できない）

## Driving it with verify.sh

Preconditions:

- `analyze-pr.mjs` が PASS して `job_id` がある
- jsdelivr（Monaco の読み込み元）に届くネットワーク

- **検索から開いて diff まで。** `verify.sh browser <RUN_ID> graph-explore.mjs <JOB_ID>` を実行する。ジャーニーは `/api/graph` から追加ノード（なければ変更ノード）を選んで `target.json` に書き、検索で開く。`steps.log` に次が出る: パネルに関数名と `version6.go:39` が出る、diff に挿入の装飾が付く、変更後の側に関数名の行が見える、「閉じる」でパネルが消える。`04-details-diff.png` に `Modified version6.go` と、緑の挿入行が写る
- **パネルの要素。** パネルのルートは `getByRole('button', { name: '閉じる' }).locator('xpath=../..')`。この中で `getByText('詳細', { exact: true })`、関数名、`<ファイル名>:<行>` を取る
- **diff の完了を待つ。** `.monaco-diff-editor .line-insert, .monaco-diff-editor .char-insert` が出るまで待つ。変更後の側のテキストは `.modified-in-monaco-diff-editor .lines-content > .view-lines` の `innerText`
- **変更のないファイル。** `graph-explore.mjs` では扱っておらず未実行。`/api/diff/<JOB_ID>` の `files[].filename` に含まれないファイルの関数（google/uuid#172 では `node.go` の `setNodeInterface`）を検索で開くと、「このファイルに変更はありません」が出る
- **GitHub リンク。** パネル内の `getByTitle('GitHub で該当行を開く')` の `href` が `https://github.com/<owner>/<repo>/blob/<sha>/<file>#L<line>` の形であることを確かめる。リンク先は開かない（外部サイト）

## Gotchas

- 差分の計算は Web Worker で非同期に走る。挿入・削除の装飾が付く前に撮ると、左右が同じ（差分なし）に見える。必ず `.line-insert` / `.char-insert` を待つ
- パネル幅は 700px で、Monaco は横幅が足りないと side-by-side をやめて inline 表示になる。`.editor.modified` ではなく `.modified-in-monaco-diff-editor` を使う
- パネルを閉じると、ブラウザのコンソールに `Uncaught Error: TextModel got disposed before DiffEditorWidget model got reset` が出る（2026-12-13、eca3dd4 時点で確認）。画面は正しく閉じる。`@monaco-editor/react` の diff エディタを unmount するときの既知の挙動で、検証の失敗ではない。ただし、diff まわりを変えたときに件数や種類が変わったら報告する
- 削除された関数（`diff_status: removed`）は、変更前（左）の側にしか定義がない。変更後の側のテキストで探すと見つからない
- `changed` のバッジは、追加された関数（`+` マーク）にも出る
