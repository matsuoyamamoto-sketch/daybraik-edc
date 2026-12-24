// クエリの画面の通しのテスト（DS-07 11 章。URS-QRY-001・002・003・005・006）: モニターがフォームの項目の印から右のパネルで手動クエリを出し、
// 施設（CRC）がクエリ一覧の行から同じパネルを開いて回答する。パネルは重ねの幕なしで、フォームを操作できるまま。
// DM は AI の下書き（準備で MCP の plan → apply で作ったもの）を承認の画面で確かめて承認し、集計で採用率を見る
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = {
  cookie: Cookie
  dm_cookie: Cookie
  monitor_cookie: Cookie
  vs_path: string
  queries_path: string
  query_drafts_path: string
  first_subject: string
}

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

test("モニターが項目の印からクエリを出し、施設がクエリ一覧から回答する（URS-QRY-001・002・006）", async ({ page, context, baseURL }) => {
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  const text = `収縮期血圧の記録をご確認ください（${Date.now()}）。`

  // モニター: VS の測定日の印 → パネル → 文面 → 出す。送った画面（フォーム）へ戻り、印に件数
  await signIn(context, baseURL!, s.monitor_cookie)
  await page.goto(s.vs_path)
  await page.getByTestId("VS_MAIN.1.VSDAT-queries").click()
  const panel = page.getByRole("dialog")
  await expect(panel.getByText("この項目にクエリはありません。")).toBeVisible()
  await panel.getByTestId("query-new-text").fill(text)
  await panel.getByTestId("query-raise").click()
  await expect(page.getByText(/クエリ Q-\d+ を出しました/)).toBeVisible()
  await expect(panel.getByText(text)).toBeVisible()
  await expect(panel.getByTestId("query-status").first()).toHaveText("未回答")
  await expect(panel.getByText("モニター", { exact: true })).toBeVisible() // 発行元（sdv.record があるのでモニター。決定 12）
  await expect(page.getByTestId("VS_MAIN.1.VSDAT-queries")).toHaveText("1")

  // 施設: クエリ一覧（初めは未回答）→ 行 → パネルで回答。広い画面（サイドバーを広げて 1400px 以上）なので、一覧を左に寄せてパネルと
  // 横に並べ、パネルはヘッダーの下から開く（段階 24-4）
  await signIn(context, baseURL!, s.cookie)
  await page.setViewportSize({ width: 1440, height: 900 })
  await page.goto(s.queries_path)
  await expect(page.getByTestId("queries-more-toggle")).toHaveAttribute("aria-expanded", "false") // 発行元・フォーム・経過日数はたたむ
  await expect(page.getByRole("heading", { name: "クエリ" })).toBeVisible()
  const row = page.getByTestId("queries").getByRole("row").filter({ hasText: text })
  await expect(row).toContainText(s.first_subject)
  await row.click()
  const card = page.getByRole("dialog").locator("[data-testid^='query-']").filter({ hasText: text }).first()
  await card.getByRole("textbox").fill("原資料を確認しました。記録のとおりです。")
  await card.getByRole("button", { name: "送る" }).click()
  await expect(page.getByText(/Q-\d+ に回答しました/)).toBeVisible()
  await expect(card.getByTestId("query-status")).toHaveText("回答済み")
  await expect(card.getByText("原資料を確認しました。記録のとおりです。")).toBeVisible()
  await expect(page.locator("[data-query-split]")).toHaveCount(1)
  const panelBox = (await page.getByRole("dialog").boundingBox())!
  const headerBox = (await page.locator(".mantine-AppShell-header").boundingBox())!
  expect(panelBox.y).toBeGreaterThanOrEqual(headerBox.y + headerBox.height) // ヘッダーの下から
  expect(panelBox.y + panelBox.height).toBeLessThanOrEqual(900) // 下の端は画面の中（ヘッダーの分だけ下に押し出さない。段階 24-5）
  // 窓の中は縦に送れる（長いやりとりでも、下の回答の欄・送るボタンまで届く）
  expect(await page.getByRole("dialog").evaluate((el) => getComputedStyle(el).overflowY)).toBe("auto")
  const tableBox = (await page.getByTestId("queries").boundingBox())!
  expect(tableBox.x + tableBox.width).toBeLessThanOrEqual(panelBox.x) // 一覧はパネルの左に収まる
  const menuBox = (await page.getByTestId("user-menu").boundingBox())!
  expect(menuBox.y + menuBox.height).toBeLessThanOrEqual(panelBox.y) // 利用者のメニューを隠さない
  expect(errors).toEqual([])
})

test("DM が AI の下書きを根拠を確かめて承認し、集計で採用率を見る（URS-QRY-003・005）", async ({ page, context, baseURL }) => {
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))

  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto(s.query_drafts_path)
  await expect(page.getByRole("heading", { name: "AI の下書き" })).toBeVisible()
  await expect(page.getByTestId("query-tab-drafts")).toContainText("1") // 承認待ちの件数
  const row = page.getByTestId("drafts").getByRole("row").filter({ hasText: "拡張期血圧が未入力です" })
  await expect(row).toContainText(s.first_subject)
  // 対象のフォームが一時保存か入力完了か（2026-12-15 のユーザーの要望）
  await expect(row.locator("[data-testid^='draft-entry-status-']")).toHaveText(/^(入力中（一時保存）|入力完了)$/)
  await row.click()
  const panel = page.getByRole("dialog")
  await expect(panel.getByTestId("draft-entry-status")).toHaveText(/^(入力中（一時保存）|入力完了)$/)
  await expect(panel.getByTestId("draft-reason")).toHaveText("通しのテストの下書き（収縮期血圧・拡張期血圧が未入力）。")
  await expect(panel.getByTestId("draft-evidence")).toContainText("収縮期血圧")
  await panel.getByTestId("draft-approve").click()
  await expect(page.getByText(/下書き D-\d+ を承認し、クエリ Q-\d+ を出しました/)).toBeVisible()
  await expect(panel.getByTestId("draft-status")).toHaveText("承認")
  await expect(page.getByTestId("drafts")).toHaveCount(0) // 承認待ちはなくなった

  await page.getByTestId("query-tab-stats").click()
  await expect(page.getByRole("heading", { name: "クエリの集計" })).toBeVisible()
  await expect(page.getByTestId("stats-adoption")).toHaveText("100%")
  expect(errors).toEqual([])
})
