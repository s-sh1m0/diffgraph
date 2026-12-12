// ジャーニー: PR URL を入力して解析を開始し、進捗画面を経てグラフ画面が出るまで。
// 使い方: verify.sh browser <RUN_ID> analyze-pr.mjs [PR_URL] [entry]
//   entry: analyze（/analyze のフォーム, 既定）| landing（/ のヒーローのフォーム）
// 成功すると OUT_DIR/job.json に job_id を書く。graph-explore.mjs はこの job_id を使う。
import { run, step, capture, expect, writeJson } from './lib.mjs'

const prUrl = process.argv[2] ?? 'https://github.com/google/uuid/pull/172'
const entry = process.argv[3] ?? 'analyze'
const m = prUrl.match(/github\.com\/([^/]+)\/([^/]+)\/pull\/(\d+)/)
if (!m) throw new Error(`not a PR URL: ${prUrl}`)
const [, owner, repo, number] = m

await run(async ({ page }) => {
  step(`entry=${entry} pr=${prUrl}`)
  await page.goto(entry === 'landing' ? '/' : '/analyze')

  const input = page.getByPlaceholder('https://github.com/owner/repo/pull/123')
  await input.waitFor()

  await input.fill('https://example.com/not-a-pr')
  const invalidMsg = page.getByText('有効な GitHub PR URL を入力してください', { exact: false })
  await invalidMsg.waitFor()
  const submit = page.getByRole('button', { name: /^解析を開始/ })
  expect(await submit.isDisabled(), '無効な URL では「解析を開始」が押せない')

  await input.fill(prUrl)
  await page.getByText(`${owner}/${repo}`, { exact: true }).waitFor()
  expect(await submit.isEnabled(), '有効な URL で「解析を開始」が押せる')
  await capture(page, '01-form-valid')

  await submit.click()
  await page.waitForURL(/\/analysis\/[^/]+$/)
  const jobId = page.url().split('/analysis/')[1]
  step(`navigated to /analysis/${jobId}`)
  writeJson('job', { job_id: jobId, pr_url: prUrl })

  const progress = page.getByText('解析中…')
  if (await progress.isVisible().catch(() => false)) await capture(page, '02-progress')

  // 解析は clone + 型チェックを含み数十秒〜数分かかる。完了したら PRMetaBar に owner/repo #N が出る。
  const meta = page.getByText(`${owner}/${repo} #${number}`, { exact: false })
  const failed = page.getByText('解析に失敗しました')
  await Promise.race([
    meta.waitFor({ timeout: 600_000 }),
    failed.waitFor({ timeout: 600_000 }).then(async () => {
      await capture(page, '03-error')
      throw new Error(`analysis error: ${await page.locator('p.text-sm').first().innerText()}`)
    }),
  ])
  await page.locator('.react-flow__node').first().waitFor()
  const nodeCount = await page.locator('.react-flow__node').count()
  expect(nodeCount > 0, `グラフにノードが描画されている (${nodeCount} 個)`)
  await capture(page, '03-graph')

  // 画面の状態をサーバ側の状態と突き合わせる（同じ Bearer 経路で API を読む）。
  const job = await page.evaluate(async (id) => (await fetch(`/api/jobs/${id}`)).json(), jobId)
  writeJson('job-status', job)
  expect(job.status === 'done', `GET /api/jobs/${jobId} が done`)
})
