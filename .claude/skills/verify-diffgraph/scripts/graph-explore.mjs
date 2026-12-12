// ジャーニー: 解析済みのグラフ画面で、表示 / クラスタの切り替え、変更ノード巡回、
// 関数検索、詳細パネルの diff 表示、パネルを閉じるまで。
// 使い方: verify.sh browser <RUN_ID> graph-explore.mjs <JOB_ID>
//   JOB_ID は analyze-pr.mjs が書く <artifacts>/analyze-pr/job.json の job_id。
import { run, step, capture, expect, writeJson } from './lib.mjs'

const jobId = process.argv[2]
if (!jobId) throw new Error('usage: graph-explore.mjs <JOB_ID>')

await run(async ({ page }) => {
  // 検索対象は API が返す変更ノードから選ぶ（画面と同じ Bearer 経路で読む）。
  await page.goto('/')
  const graph = await page.evaluate(
    async (id) => (await fetch(`/api/graph/${id}`)).json(),
    jobId,
  )
  const { owner, repo, number } = graph.pr
  const target =
    graph.graph.nodes.find((n) => n.diff_status === 'added') ??
    graph.graph.nodes.find((n) => n.changed)
  if (!target) throw new Error('graph has no changed node to search for')
  writeJson('target', target)
  step(`target node: ${target.id} (${target.file}:${target.line})`)

  await page.goto(`/analysis/${jobId}`)
  await page.getByText(`${owner}/${repo} #${number}`, { exact: false }).waitFor()
  await page.locator('.react-flow__node').first().waitFor()
  const impactCount = await page.locator('.react-flow__node').count()

  // 表示: 全体 ⇄ 変更影響
  await page.getByRole('button', { name: '全体', exact: true }).click()
  await expectPressed(page, '全体')
  await page.waitForTimeout(500)
  const allCount = await page.locator('.react-flow__node').count()
  expect(allCount >= impactCount, `全体表示のノード数 ${allCount} >= 変更影響表示 ${impactCount}`)
  await capture(page, '01-view-all')
  await page.getByRole('button', { name: '変更影響', exact: true }).click()
  await expectPressed(page, '変更影響')

  // クラスタ: Package / File / Louvain
  for (const mode of ['Package', 'File', 'Louvain']) {
    await page.getByRole('button', { name: mode, exact: true }).click()
    await expectPressed(page, mode)
    await page.locator('.react-flow__node').first().waitFor()
    if (mode !== 'Louvain') await capture(page, `02-cluster-${mode.toLowerCase()}`)
  }

  // 変更ノード巡回: 「次の変更ノード」でカウンタが 1 から始まる
  // カウンタ行 = 「次の変更ノード」ボタンを含む最も内側の div（ancestor は文書順なので last）
  const nav = page.locator('div', { has: page.getByRole('button', { name: '次の変更ノード' }) }).last()
  const before = (await nav.innerText()).replace(/\s+/g, ' ')
  await page.getByRole('button', { name: '次の変更ノード' }).click()
  const after = (await nav.innerText()).replace(/\s+/g, ' ')
  expect(/^- \/ \d+/.test(before) && /^1 \/ \d+/.test(after), `変更ノード巡回カウンタ "${before}" → "${after}"`)

  // 検索 → ジャンプ → 詳細パネル
  const search = page.getByRole('textbox', { name: '関数・パッケージを検索' })
  await search.fill(target.name)
  await page.getByRole('button', { name: new RegExp(target.name) }).first().waitFor()
  await capture(page, '03-search-dropdown')
  await search.press('Enter')

  // 詳細パネルのルート = 「閉じる」ボタン → ヘッダ行 → パネル
  const panel = page.getByRole('button', { name: '閉じる' }).locator('xpath=../..')
  await panel.getByText('詳細', { exact: true }).waitFor()
  await panel.getByText(target.name, { exact: true }).waitFor()
  expect(true, `詳細パネルに ${target.name} が出る`)
  await panel.getByText(`${target.file.split('/').pop()}:${target.line}`).waitFor()
  expect(true, `詳細パネルに定義位置 ${target.file.split('/').pop()}:${target.line} が出る`)

  // diff: Monaco の diff エディタが変更後ファイルを描画する
  await page.locator('.monaco-diff-editor').waitFor({ timeout: 60_000 })
  await page.locator('.monaco-diff-editor .view-lines').last().waitFor()
  // 差分計算は Web Worker で非同期に走る。挿入行の装飾が付くまで待たないと、
  // 差分なし（左右同一）に見える途中状態を撮ってしまう。
  await page.locator('.monaco-diff-editor .line-insert, .monaco-diff-editor .char-insert').first().waitFor({ timeout: 30_000 })
  expect(true, 'diff エディタに挿入行の装飾が付いている（差分計算が完了）')
  const modified = await page.locator('.modified-in-monaco-diff-editor .lines-content > .view-lines').innerText()
  expect(
    modified.includes(target.name),
    `diff の変更後側に ${target.name} の定義が見えている（定義行までスクロール済み）`,
  )
  await capture(page, '04-details-diff')

  await page.getByRole('button', { name: '閉じる' }).click()
  await page.getByText('詳細', { exact: true }).waitFor({ state: 'detached' })
  expect(true, '「閉じる」で詳細パネルが消える')
  await capture(page, '05-panel-closed')
})

async function expectPressed(page, name) {
  const btn = page.getByRole('button', { name, exact: true })
  await btn.and(page.locator('[aria-pressed="true"]')).waitFor()
  expect(true, `「${name}」が aria-pressed=true`)
}
