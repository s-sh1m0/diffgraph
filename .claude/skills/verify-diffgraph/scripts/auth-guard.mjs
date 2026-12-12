// ジャーニー: 未ログインのユーザーが保護ページを開くと /login に送られ、
// 「GitHub でログイン」が GitHub の OAuth 認可画面へリダイレクトすること。
// OAuth の同意そのものは人間の GitHub 操作が要るので、このジャーニーは認可 URL までを確かめる。
// 使い方: verify.sh browser <RUN_ID> auth-guard.mjs
import { run, step, capture, expect } from './lib.mjs'

await run(
  async ({ page }) => {
    await page.goto('/analyze')
    await page.waitForURL(/\/login$/)
    const me = await page.evaluate(async () => (await fetch('/auth/me')).status)
    expect(me === 401, `未ログインの /auth/me が 401（実際 ${me}）`)
    expect(true, '/analyze → /login にリダイレクトされる')
    const login = page.getByRole('link', { name: 'GitHub でログイン' })
    await login.waitFor()
    expect((await login.getAttribute('href')) === '/auth/github', 'ログインリンクの href が /auth/github')
    await capture(page, '01-login')

    const res = await page.request.get('/auth/github', { maxRedirects: 0 })
    const location = res.headers()['location'] ?? ''
    step(`GET /auth/github -> ${res.status()} ${location.replace(/state=[^&]+/, 'state=…')}`)
    expect(
      res.status() >= 300 && res.status() < 400 && location.startsWith('https://github.com/login/oauth/authorize'),
      '/auth/github が GitHub の認可 URL へリダイレクトする',
    )

    await page.goto('/')
    const navLogin = page.getByRole('link', { name: 'ログイン', exact: true })
    await navLogin.waitFor()
    expect((await navLogin.getAttribute('href')) === '/auth/github', 'ランディングのナビに「ログイン」が出る')
    await capture(page, '02-landing-guest')
  },
  { authed: false },
)
