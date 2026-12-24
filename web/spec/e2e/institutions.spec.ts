// 医療機関の辞書の通しのテスト（DS-04 21 章。2026-12-18。URS-SITE-005）: 辞書の管理者（INSTITUTION_MGR）が架空の辞書の CSV（3 行）を
// 画面で取り込み、増減を見て確かめの窓を経て入れ替える。DM が施設の追加の画面で施設名に入れると候補が出て、選ぶと施設名・英語名・
// 医療機関コードが入る。英語名のない候補を選び直すと英語名が空になる。保存はしない（ほかのテストの施設を変えない）
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = { dm_cookie: Cookie; institutions: { cookie: Cookie; path: string; csv: string; new_site_path: string } }

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

test("辞書の管理者が CSV を取り込んで入れ替え、DM が施設の追加の画面で候補を選ぶと施設名・英語名・医療機関コードが入る（URS-SITE-005）", async ({
  page,
  context,
  baseURL,
}) => {
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))

  await signIn(context, baseURL!, s.institutions.cookie)
  await page.goto(s.institutions.path)
  await expect(page.getByRole("heading", { name: "医療機関の辞書", level: 2 })).toBeVisible()
  await page.locator('input[type="file"]').setInputFiles(s.institutions.csv)
  await page.getByRole("button", { name: "取り込む" }).click()
  await expect(page.getByText("辞書を取り込みました（3 件）", { exact: false })).toBeVisible()
  const staged = page.getByTestId("staged")
  await expect(staged).toContainText("institutions.csv")
  await expect(page.getByTestId("diff-added")).toBeVisible()

  await staged.getByRole("button", { name: "この辞書に入れ替える" }).click()
  const dialog = page.getByRole("dialog")
  await expect(dialog).toContainText("医療機関の辞書を入れ替えますか")
  await dialog.getByRole("button", { name: "この辞書に入れ替える" }).click()
  await expect(page.getByText("医療機関の辞書を入れ替えました（3 件）。")).toBeVisible()
  await expect(page.getByTestId("staged")).toHaveCount(0)
  await expect(page.getByTestId("history")).toContainText("今の辞書")

  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto(s.institutions.new_site_path)
  await expect(page.getByTestId("institution-attribution")).toBeVisible()
  const name = page.getByTestId("institution-name")
  await name.fill("通しのテスト 千代田")
  const options = page.getByTestId("institution-options")
  await expect(options.getByRole("option")).toHaveCount(2)
  await options.getByRole("option", { name: /通しのテスト架空大学病院/ }).click()
  await expect(name).toHaveValue("通しのテスト架空大学病院")
  await expect(page.getByLabel("施設名（英語）")).toHaveValue("E2E Fictional University Hospital")
  await expect(page.getByLabel("医療機関コード")).toHaveValue("1319990001")

  // 英語名のない候補を選び直すと、前の英語名を残さない
  await name.fill("つうしのてすと")
  await expect(options.getByRole("option")).toHaveCount(1) // フリガナ（ひらがなでも）で探せる
  await name.fill("架空クリニック")
  await options.getByRole("option", { name: /通しのテスト架空クリニック/ }).click()
  await expect(page.getByLabel("施設名（英語）")).toHaveValue("")
  await expect(page.getByLabel("医療機関コード")).toHaveValue("1319990002")
  expect(errors).toEqual([])
})
