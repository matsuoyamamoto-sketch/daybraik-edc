// キーオープンの通しのテスト（DS-09 決定 21・8.1。2026-12-14・15 のユーザーの決定）: 試験単位のロックがかかった試験 E2K で、
// DM がサイドバーの「キーオープン」（フリーズとロックのすぐ下。2026-12-15 のユーザーの選択で独立した画面にした）から理由を付けて
// 電子署名で申請し、LEAD_DM が同じ画面でコメントを付けて電子署名で承認する。承認の後は「キーオープン済み」になり、
// 出力の画面にデータの出力に割付群が入ると出る
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type Login = { login: string; password: string }
type State = {
  key_open: { study_path: string; key_open_path: string; exports_path: string; dm_cookie: Cookie; lead_cookie: Cookie; dm: Login; lead: Login }
}

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

// 署名のダイアログ: そのセッションで最初の署名はログイン ID も入れる
async function sign(page: Page, who: Login) {
  const dialog = page.getByTestId("sign-dialog")
  await expect(dialog.getByTestId("sign-meaning")).not.toBeEmpty()
  const login = dialog.getByTestId("sign-login")
  if (await login.isVisible()) await login.fill(who.login)
  await dialog.getByTestId("sign-password").fill(who.password)
  await dialog.getByTestId("sign-submit").click()
}

test("DM が署名して申請し、LEAD_DM が署名して承認すると、キーオープン済みになる（DS-09 8.1）", async ({ page, context, baseURL }) => {
  const k = state().key_open
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))

  // DM: 理由を入れて署名のダイアログ（意味の文・理由・取り消せない注意）→ 申請
  await signIn(context, baseURL!, k.dm_cookie)
  await page.goto(k.study_path)
  const nav = page.getByRole("navigation")
  const links = nav.getByRole("link")
  const labels = await links.allTextContents()
  expect(labels.indexOf("キーオープン")).toBe(labels.indexOf("フリーズとロック") + 1) // フリーズとロックのすぐ下
  await nav.getByRole("link", { name: "キーオープン", exact: true }).click()
  await expect(page).toHaveURL(new RegExp(`${k.key_open_path}$`))
  await expect(page.getByRole("heading", { name: "キーオープン", exact: true })).toBeVisible()
  const card = page.getByTestId("key-open")
  const badge = page.getByTestId("key-open-state")
  await expect(badge).toHaveText("申請できます")
  await expect(card.getByTestId("key-open-request")).toBeDisabled()
  await card.getByTestId("key-open-reason").fill("データベースを固定し、最終解析を始めるため（通しのテスト）")
  await card.getByTestId("key-open-request").click()
  await expect(page.getByTestId("sign-meaning")).toContainText("試験の全症例の割付群を開くことを申請します")
  await expect(page.getByTestId("key-open-sign-text")).toContainText("最終解析を始めるため")
  await expect(page.getByTestId("sign-targets")).toContainText("割付 1 例")
  await sign(page, k.dm)
  await expect(page.getByText("キーオープンを申請しました。")).toBeVisible()
  await expect(badge).toHaveText("承認待ち")
  await expect(card.getByTestId("key-open-waiting")).toContainText("自分の申請")
  await expect(card.getByTestId("key-open-withdraw")).toBeVisible()

  // LEAD_DM: コメントを入れて承認（署名）
  await signIn(context, baseURL!, k.lead_cookie)
  await page.goto(k.key_open_path)
  await expect(card.getByTestId("key-open-current")).toContainText("最終解析を始めるため")
  await expect(card.getByTestId("key-open-approve")).toBeDisabled()
  await card.getByTestId("key-open-comment").fill("ロックと割付の数を確かめた")
  await card.getByTestId("key-open-approve").click()
  await expect(page.getByTestId("sign-meaning")).toContainText("取り消せません")
  await sign(page, k.lead)
  await expect(page.getByText("キーオープンを承認しました。")).toBeVisible()
  await expect(badge).toHaveText("キーオープン済み")
  await expect(card.getByTestId("key-open-done")).toBeVisible()
  await expect(card.getByTestId("key-open-signatures")).toContainText("割付群を開くことを承認します")
  await expect(card.getByTestId("key-open-approve")).toHaveCount(0)

  // 出力の画面（DM）: データの出力に割付群が入ると出る
  await signIn(context, baseURL!, k.dm_cookie)
  await page.goto(k.exports_path)
  await expect(page.getByTestId("export-key-open")).toContainText("キーオープン済み")
  expect(errors).toEqual([])
})
