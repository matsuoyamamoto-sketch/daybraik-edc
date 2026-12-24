// 利用者情報の変更の通しのテスト（DS-02 3.1。段階 17 の 17-3。2026-12-19。URS-USR-003・URS-ESG-004）: 利用者の管理者が、利用者の詳細で
// メールアドレスを変えて理由を入れ、確かめの窓（ログイン ID が変わる）で変えると、見出しのログイン ID が新しいメール（小文字）になり、
// 前のログイン ID が並ぶ。本人はアカウントの画面で氏名だけを変える（メールの欄はない）
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = {
  admin_cookie: Cookie
  profile: { path: string; login: string; tag: string; self_cookie: Cookie }
}

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

test("利用者の管理者がメールアドレスを変えると、確かめの窓の後にログイン ID も変わり、前の ID が並ぶ（URS-ESG-004）", async ({ page, context, baseURL }) => {
  const s = state()
  const email = `E2E.Moved.${s.profile.tag}@Example.org`
  await signIn(context, baseURL!, s.admin_cookie)
  await page.goto(s.profile.path)
  await expect(page.getByRole("heading", { name: s.profile.login })).toBeVisible()

  const form = page.getByTestId("profile-form")
  await form.getByLabel("メールアドレス").fill(email)
  await form.getByRole("textbox", { name: "理由" }).fill("所属の変更の届け出")
  await form.getByRole("button", { name: "変える" }).click()
  const confirm = page.getByRole("dialog")
  await expect(confirm).toContainText(`ログイン ID が ${s.profile.login} から ${email.toLowerCase()} に変わります。`)
  await page.getByTestId("profile-confirm").click()

  await expect(page.getByText(`利用者情報を変えました。ログイン ID は ${email.toLowerCase()} になりました。`)).toBeVisible()
  await expect(page.getByRole("heading", { name: email.toLowerCase() })).toBeVisible()
  await expect(page.getByTestId("previous-logins")).toContainText(s.profile.login)
})

test("本人はアカウントの画面で氏名だけを変える", async ({ page, context, baseURL }) => {
  const s = state()
  await signIn(context, baseURL!, s.profile.self_cookie)
  await page.goto("/account")
  const form = page.getByTestId("account-name-form")
  await expect(form.getByLabel("メールアドレス")).toHaveCount(0)
  const save = form.getByRole("button", { name: "保存する" })
  await expect(save).toBeDisabled()
  await form.getByLabel("氏名（英字）").fill("E2E Global User")
  await save.click()
  await expect(page.getByText("氏名を変えました。")).toBeVisible()
  await expect(page.getByRole("row", { name: /氏名/ })).toContainText("E2E Global User")
})
