// 手で見て回る案内（devenv/opscheck/view_steps.html の 1・3・5）が、定期の実行に任せたまま、そのとおりに動くことを確かめる。
//   view.sh を動かした後に: npx playwright test -c playwright.ops.config.ts view
// 流すと v1.1 が公開される。ふだんの通し（opscheck）には入れない（EDC_OPS_VIEW=1 のときだけ）
import { createHash, randomBytes } from "node:crypto"
import { readFileSync } from "node:fs"
import { expect, test } from "@playwright/test"
import { OID, URLS, as, email, errors, load, login, protocolPdf, sign } from "./helpers"

test.skip(process.env.EDC_OPS_VIEW !== "1", "view.sh を動かしているときだけ")
const wait = { timeout: 90_000, intervals: [3000] }

test("案内のページ: ログインの情報・S3・メールが出る", async ({ page }) => {
  await page.goto("https://aws.localhost:3202/login")
  await expect(page.locator(".otp")).toHaveCount(10)
  await page.goto("https://aws.localhost:3202/s3")
  await expect(page.locator("body")).toContainText("まで消せない")
  await expect(page.locator("body")).toContainText("NO_THREATS_FOUND")
  await page.goto("https://aws.localhost:3202/mails")
  expect(await page.locator("details").count()).toBeGreaterThan(5)
})

test("1. 原本: 登録 → 自動で検査済み → ダウンロード", async ({ browser }) => {
  const pdf = await protocolPdf(browser, "1.1")
  await as(browser, "uat", "dm", async (page) => {
    await page.goto(`${load().uatStudy}/protocols`)
    await page.getByRole("textbox", { name: "版", exact: true }).fill("1.1")
    const [chooser] = await Promise.all([page.waitForEvent("filechooser"), page.getByLabel(/^ファイル( \*)?$/).click()])
    await chooser.setFiles({ name: "protocol_v1.1.pdf", mimeType: "application/pdf", buffer: pdf })
    await page.getByRole("button", { name: "登録する" }).click()
    await expect(page.getByText("原本を登録しました。")).toBeVisible()
    const link = page.getByTestId("protocol-documents").getByRole("link", { name: "protocol_v1.1.pdf" })
    await expect(async () => {
      await page.reload()
      await expect(link).toBeVisible({ timeout: 1000 })
    }).toPass(wait)
    const [file] = await Promise.all([page.waitForEvent("download"), link.click()])
    expect(readFileSync((await file.path())!).equals(pdf)).toBe(true)
  })
})

test("3. 公開: 画面編集 → UAT 展開 → 試行 → 申請 → 本番環境の承認 → v1.1", async ({ browser }) => {
  const [uat, prod] = [load().uatStudy as string, load().prodStudy as string]
  await as(browser, "uat", "dm", async (page) => {
    // 途中で落ちて流し直すときは、できている r2 から
    if ((await page.goto(`${uat}/versions/r2`))!.status() === 404) {
      await page.goto(`${uat}/versions/r1`)
      await page.getByTestId("viewer-tab-overview").click()
      await page.getByTestId("edit-matrix-event:SCR").click()
      await page.getByTestId("edit-form-up-IE").click()
      await page.getByTestId("edit-put").click()
      await page.getByTestId("edit-check").click()
      await page.getByTestId("edit-confirm-reason").fill("フォームの並びを直した")
      await page.getByTestId("edit-confirm-apply").click()
      await expect(page).toHaveURL(/versions\/r2/)
    }
    await page.getByRole("tab", { name: "版の情報" }).click()
    await page.getByLabel("リリースの説明（5〜1000 文字）").fill("フォームの並びの UAT 展開")
    await page.getByTestId("deploy-submit").click()
    await expect(page.getByText(/UAT 版 .+ を作り、UAT のフォームを付け替えました。/)).toBeVisible()
    await page.goto(`${uat}/check_runs`)
    await page.getByTestId("check-trial-submit").click()
    await expect(page.getByText(/UAT の試行（実行 \d+）を流しました。/)).toBeVisible()
    await page.goto(`${uat}/release`)
    await expect(page.locator("tr[data-caution='1']")).toContainText("何も評価していません")
    await page.getByTestId("release-note").fill("フォームの並びの公開")
    await page.getByTestId("release-submit").click()
    await expect(page.getByTestId("release-waiting")).toBeVisible()
    await as(browser, "prod", "lead", async (lead) => {
      await expect(async () => {
        await lead.goto(`${prod}/requests`)
        await lead.getByTestId("change-requests").getByRole("link").first().click({ timeout: 2000 })
        await expect(lead.getByTestId("publish-approve")).toBeVisible({ timeout: 2000 })
      }).toPass(wait)
      await lead.getByTestId("publish-approve").click()
      await sign(lead, "lead")
      await expect(lead.getByTestId("publish-approval")).toContainText("運用 lead")
    })
    await expect(async () => {
      await page.reload()
      await expect(page.getByTestId("release-published")).toHaveText("v1.1", { timeout: 1000 })
    }).toPass(wait)
  })
  expect(errors).toEqual([])
})

// Claude Code と同じ順で要求する（PKCE・resource・localhost の空いているポートの戻り先）。流すと、DM の前の接続は失効する
for (const env of ["uat", "prod"] as const) test(`MCP: ${env} にログイン → 許可 → トークン → 道具を呼ぶ`, async ({ browser, request }) => {
  const [base, callback] = [URLS[env], "http://localhost:49731/callback"] // 登録にはないポート
  const verifier = randomBytes(32).toString("base64url")
  const state = randomBytes(16).toString("base64url")
  const meta = await (await request.get(`${base}/.well-known/oauth-protected-resource/mcp`)).json()
  expect(meta.resource).toBe(`${base}/mcp`)
  let code = ""
  await as(browser, env, "dm", async (page) => {
    const query = new URLSearchParams({
      response_type: "code", client_id: "claude-code", redirect_uri: callback, resource: meta.resource, state, scope: meta.scopes_supported.join(" "),
      code_challenge: createHash("sha256").update(verifier).digest("base64url"), code_challenge_method: "S256",
    })
    await page.goto(`/oauth/authorize?${query}`)
    if (page.url().includes("/login")) {
      await login(page, env, "dm")
      await page.goto(`/oauth/authorize?${query}`)
    }
    await expect(page.getByTestId("oauth-scopes")).toContainText("edc.read")
    // 受け口は動かしていないので、戻り先への要求だけを見る（CSP で止められれば、要求が出ずに落ちる）
    const [back] = await Promise.all([page.waitForRequest((r) => r.url().startsWith(callback)), page.getByRole("button", { name: "許可する" }).click()])
    const got = new URL(back.url()).searchParams
    expect(got.get("state")).toBe(state)
    expect(got.get("iss")).toBe(base)
    code = got.get("code")!
  })
  const token = await request.post(`${base}/oauth/token`, {
    form: { grant_type: "authorization_code", client_id: "claude-code", code, redirect_uri: callback, code_verifier: verifier, resource: meta.resource },
  })
  expect(token.status()).toBe(200)
  const { access_token } = await token.json()
  const rpc = async (method: string, params: object = {}) => {
    const r = await request.post(`${base}/mcp`, {
      headers: { authorization: `Bearer ${access_token}`, accept: "application/json, text/event-stream" }, data: { jsonrpc: "2.0", id: 1, method, params },
    })
    expect(r.status()).toBe(200)
    return JSON.stringify(await r.json())
  }
  // 試験の設定を変える道具は、本番環境には出ない
  const tools = await rpc("tools/list")
  expect(tools).toContain('"study_list"')
  expect(tools.includes('"spec_apply"')).toBe(env === "uat")
  expect(await rpc("tools/call", { name: "whoami", arguments: {} })).toContain(email("dm"))
  expect(await rpc("tools/call", { name: "study_list", arguments: {} })).toContain(OID)
  await request.post(`${base}/oauth/revoke`, { form: { client_id: "claude-code", token: access_token } })
})
