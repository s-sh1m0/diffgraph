# グラフを操作する

解析が完了した `/analysis/<jobId>` では、変更された関数とその呼び出し関係が、クラスタ単位のグラフとして表示される。ユーザーは、表示範囲（変更影響 / 全体）とクラスタの分け方（Louvain / Package / File）を切り替え、クラスタの展開と折畳、変更ノードの巡回、関数名での検索ジャンプを行う。

## Sub-features

- `graph-view-mode`: 表示の「変更影響」と「全体」を切り替える
- `graph-cluster-mode`: クラスタの「Louvain」「Package」「File」を切り替える
- `graph-expand`: 「展開」「折畳」と、クラスタ見出しの「クラスタを折りたたむ」
- `graph-changed-nav`: 「前の変更ノード」「次の変更ノード」で変更ノードを巡回する（カウンタ `i / N 変更`）
- `graph-search`: 「関数・パッケージを検索」で候補を出し、Enter かクリックでそのノードへジャンプして選択する
- `graph-legend`: 凡例（追加 / 変更 / 削除された関数、追加 / 削除された呼び出し、interface の実装）と、選択中に出るフォーカスの凡例（呼び出し元 / 呼び出し先の数）

## How to get to it (user POV)

- PR の解析が完了すると、自動でこの画面になる
- `/analysis/<jobId>` を直接開く（ログイン必須）
- API: `GET /api/graph/<jobId>?cluster=louvain|package|file`（画面と同じデータ）

## Driving it with verify.sh

Preconditions:

- `analyze-pr.mjs` が PASS して、`.verify-artifacts/<RUN_ID>/analyze-pr/job.json` に `job_id` がある
- google/uuid#172 の場合、変更影響の表示で 2 クラスタ・10 ノード・変更ノード 5 個

- **一連の操作。** `verify.sh browser <RUN_ID> graph-explore.mjs <JOB_ID>` を実行する。`steps.log` に次が出る: 「全体」「変更影響」「Package」「File」「Louvain」がそれぞれ `aria-pressed=true` になる、全体のノード数が変更影響のノード数以上、カウンタが `- / 5 変更` から `1 / 5 変更` になる
- **表示の切り替え。** `getByRole('button', { name: '全体', exact: true })` をクリックすると、同じボタンが `aria-pressed="true"` になる。`.react-flow__node` の数は、変更影響のときの数以上になる。`01-view-all.png`
- **クラスタの切り替え。** `Package` / `File` / `Louvain` のボタンを押すと、そのボタンが `aria-pressed="true"` になり、クラスタ見出し（ARIA では `group: <ラベル> −`）が変わる。`02-cluster-package.png` と `02-cluster-file.png`。サーバ側は `verify.sh api <RUN_ID> GET '/api/graph/<JOB_ID>?cluster=package'` の `clusters[].label` と突き合わせる
- **変更ノードの巡回。** 「次の変更ノード」を押すと、カウンタ行（このボタンを含む最も内側の div）が `1 / N 変更` になり、そのノードが選ばれて画面の中央に来る。「前の変更ノード」は最初に押すと `N / N` になる
- **検索。** `getByRole('textbox', { name: '関数・パッケージを検索' })` に関数名を入れると候補のボタンが出る（`03-search-dropdown.png`）。Enter で先頭の候補へジャンプし、詳細パネルが開く（[関数の詳細と diff](./function-details.md) に続く）。一致しないと「一致する関数がありません」が出る。Escape で検索をクリアする
- **展開と折畳。** 「折畳」を押すとクラスタがまとまり、「展開」で戻る。個別のクラスタは見出しの `aria-label="クラスタを折りたたむ"` で畳む。折畳のあとは `.react-flow__node` の数が減るはず（このマップを作った時点ではジャーニー化しておらず未実行。初めて検証した人がここを確定させる）

## Gotchas

- 小さな PR では、「全体」と「変更影響」のノード数が同じになることがある（google/uuid#172 はどちらも 10）。表示の切り替えに関する変更を検証するときは、影響範囲の外に関数を持つ PR を選び、数が変わることを確かめる
- `getByRole('button', { name: '全体' })` は `exact: true` を付けないと、ほかのボタンにも部分一致しうる
- カウンタの数字は `<span>` に分かれているので、`getByText('1')` では別の要素に当たる。カウンタ行の `innerText` を空白で正規化して比べる
- 検索の候補は、今描画しているビュー（変更影響 / 全体）の関数だけ。変更影響の外にある関数を探すときは、先に「全体」に切り替える
- レイヤ違反の警告（LayeringAlert）と interface メソッドの展開は、google/uuid#172 では出ない。これらを検証するときは、その性質を持つ PR を選んで証拠に書く
- 凡例やコントロールのパネルが、グラフのノードに重なることがある。ノードをクリックする前に、検索や変更ノード巡回で中央に寄せる
