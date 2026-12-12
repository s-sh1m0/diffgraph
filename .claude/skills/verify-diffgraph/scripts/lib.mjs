// ジャーニー共通のヘルパ。verify.sh browser から Playwright コンテナ内で読み込まれる。
// BASE_URL / GH_TOKEN / OUT_DIR は verify.sh が渡す。
import { chromium } from 'playwright'
import { writeFileSync, appendFileSync } from 'node:fs'

const BASE_URL = process.env.BASE_URL
const OUT_DIR = process.env.OUT_DIR ?? '/out'
const TOKEN = process.env.GH_TOKEN

// openApp はブラウザを起動し、同一オリジンの /api/ と /auth/ にだけ Bearer を付けたページを返す。
// トークンは CDN（Monaco の jsdelivr）や GitHub など他オリジンには送らない。
// authed=false なら未ログインのユーザーとして開く。
export async function openApp({ authed = true } = {}) {
  if (!BASE_URL) throw new Error('BASE_URL is not set (run through verify.sh browser)')
  const browser = await chromium.launch()
  const context = await browser.newContext({ baseURL: BASE_URL, viewport: { width: 1440, height: 900 } })
  if (authed) {
    if (!TOKEN) throw new Error('GH_TOKEN is not set')
    const origin = new URL(BASE_URL).origin
    await context.route(
      (url) => url.origin === origin && /^\/(api|auth)\//.test(url.pathname),
      (route) =>
        route.continue({
          headers: { ...route.request().headers(), authorization: `Bearer ${TOKEN}` },
        }),
    )
  }
  const page = await context.newPage()
  const consoleErrors = []
  page.on('console', (m) => m.type() === 'error' && consoleErrors.push(m.text()))
  page.on('pageerror', (e) => consoleErrors.push(String(e)))
  return { browser, context, page, consoleErrors }
}

// step は操作とその結果をログに残す。ログは OUT_DIR/steps.log に追記される。
export function step(msg) {
  const line = `[${new Date().toISOString()}] ${msg}`
  console.log(line)
  appendFileSync(`${OUT_DIR}/steps.log`, line + '\n')
}

// capture はスクリーンショットと ARIA スナップショットを name で保存する。
export async function capture(page, name) {
  await page.screenshot({ path: `${OUT_DIR}/${name}.png`, fullPage: false })
  writeFileSync(`${OUT_DIR}/${name}.aria.txt`, await page.locator('body').ariaSnapshot())
  step(`captured ${name}.png / ${name}.aria.txt (url=${page.url()})`)
}

export function writeJson(name, data) {
  writeFileSync(`${OUT_DIR}/${name}.json`, JSON.stringify(data, null, 2))
}

// run はジャーニー本体を実行し、失敗時は failure.png を残して非 0 で終わる。
export async function run(fn, opts = {}) {
  const app = await openApp(opts)
  try {
    await fn(app)
    if (app.consoleErrors.length) step(`console errors:\n  ${app.consoleErrors.join('\n  ')}`)
    step('RESULT: PASS')
  } catch (e) {
    step(`RESULT: FAIL ${e instanceof Error ? e.stack : e}`)
    await app.page.screenshot({ path: `${OUT_DIR}/failure.png` }).catch(() => {})
    process.exitCode = 1
  } finally {
    await app.browser.close()
  }
}

export function expect(cond, msg) {
  if (!cond) throw new Error(`assertion failed: ${msg}`)
  step(`ok: ${msg}`)
}
