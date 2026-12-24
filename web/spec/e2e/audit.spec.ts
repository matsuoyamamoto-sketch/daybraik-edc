// 監査証跡の画面の通しのテスト（DS-12 8 章。段階 15 の 15-1。URS-AUD-005〜007）: DM がサイドバーから監査証跡を開き、新しい順の一覧を
// 症例・フォームで絞り、行のパネルで値と UTC の日時を見る。アクセスログのタブで自分の検索（audit_view）を見つけ、署名の検証のタブで
// 今すぐ検証し、MCP の plan のタブで AI の変更の plan を開く
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = { dm_cookie: Cookie; study_path?: string; audit_path: string; audit_subject: string }

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

test("DM が監査証跡を絞って読み、アクセスログ・署名の検証・MCP の plan のタブを使う（URS-AUD-005〜007）", async ({ page, context, baseURL }) => {
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  await signIn(context, baseURL!, s.dm_cookie)

  await page.goto(s.audit_path)
  await expect(page.getByRole("heading", { name: "監査証跡" })).toBeVisible()
  await expect(page.getByRole("link", { name: "監査証跡" })).toBeVisible() // サイドバー
  const rows = page.getByTestId("audit-rows").locator("tbody tr")
  await expect(rows.first()).toBeVisible()
  // 新しい順（行の番号が大きい順）
  const ids = await rows.evaluateAll((trs) => trs.map((tr) => Number(tr.getAttribute("data-testid")!.replace("audit-row-", ""))))
  expect(ids).toEqual([...ids].sort((a, b) => b - a))

  // 症例とフォームで絞る → 値の入力の行。パネルに UTC の日時と値
  await page.getByTestId("audit-filter-subject").fill(s.audit_subject)
  await page.getByTestId("audit-filter-form").click()
  await page.getByRole("option", { name: /（VS）/ }).click()
  await page.getByTestId("audit-search").click()
  await expect(page).toHaveURL(/subject=/)
  const valueRow = rows.filter({ hasText: "値の入力" }).first()
  await expect(valueRow).toBeVisible()
  await valueRow.click()
  const panel = page.getByTestId("audit-detail")
  await expect(panel).toContainText("日時（UTC）")
  await expect(panel).toContainText(s.audit_subject)
  await expect(panel.getByTestId("audit-new-value")).not.toBeEmpty()

  // アクセスログ: 今の検索が audit_view として残っている
  await page.getByTestId("audit-tab-access").click()
  await expect(page).toHaveURL(/\/audit\/access/)
  const access = page.getByTestId("access-rows").locator("tbody tr")
  await expect(access.filter({ hasText: "監査証跡の閲覧" }).first()).toBeVisible()
  await access.filter({ hasText: "audit_search" }).first().click()
  await expect(page.getByTestId("access-detail")).toContainText(s.audit_subject)

  // 画面での閲覧の記録（DS-01 8 章）: 症例の詳細を開くと、アクセスログを症例番号で絞って見つかる
  const accessUrl = page.url().split("?")[0]
  await page.goto(s.audit_path.replace(/\/audit.*$/, "/subjects"))
  await page.getByRole("link", { name: s.audit_subject, exact: true }).first().click()
  await expect(page).toHaveURL(/\/subjects\/\d+/)
  await page.goto(accessUrl)
  await page.getByTestId("access-filter-subject").fill(s.audit_subject)
  await page.getByTestId("access-search").click()
  await expect(page).toHaveURL(/subject=/)
  await expect(access.first()).toContainText("症例の詳細")
  await expect(access.first()).toContainText(s.audit_subject)
  await page.screenshot({ path: "tmp/e2e/access_subject.png" })

  // 署名の検証: 今すぐ検証する → 確かめのダイアログ → 結果の知らせと記録
  await page.getByTestId("audit-tab-verifications").click()
  await page.getByTestId("verify-now").click()
  await page.getByRole("dialog").getByRole("button", { name: "今すぐ検証する" }).click()
  await expect(page.getByText(/検証しました/)).toBeVisible()
  await expect(page.getByTestId("verification-rows").locator("tbody tr").first()).toContainText("求めたとき")

  // MCP の plan: AI の変更（spec_plan）の plan を開く
  await page.getByTestId("audit-tab-plans").click()
  const plan = page.getByTestId("plan-rows").locator("tbody tr").filter({ hasText: "spec_plan" }).first()
  await expect(plan).toContainText("適用済み")
  await plan.click()
  await expect(page.getByTestId("plan-panel")).toBeVisible()
  await expect(page.getByTestId("plan-changes")).not.toBeEmpty()

  expect(errors).toEqual([])
})
