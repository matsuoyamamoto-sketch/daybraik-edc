// AI の変更とレビュー（DS-03 8.3・決定 13・14。2026-12-12 のユーザーの決定）の通しのテスト。準備（edc:e2e:prepare）は、Claude Code が
// MCP で体重のソフトレンジのチェック（EC.VS.004）を足した改訂（review_path。未レビュー）を作る。DM にはその改訂を UAT に展開できない
// ことを示し、データマネジメント責任者が版の詳細の「AI の変更とレビュー」で行を選んで右のパネルを開き、理由を書いて差し戻すと、チェックを消した
// 次の改訂ができて、そこで差し戻しの記録を開く
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = { dm_cookie: Cookie; lead_cookie: Cookie; review_path: string }

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

function watchErrors(page: Page): string[] {
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(`pageerror: ${e.message}`))
  page.on("console", (m) => {
    if (m.type() === "error" && /Content Security Policy|Refused to/.test(m.text())) errors.push(`csp: ${m.text()}`)
  })
  return errors
}

const signIn = async (context: BrowserContext, baseURL: string, cookie: Cookie) =>
  context.addCookies([{ ...cookie, domain: new URL(baseURL).hostname, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])

test("DM: 未レビューの AI 支援要素がある改訂は UAT に展開できない（DS-03 決定 14）", async ({ page, context, baseURL }) => {
  await signIn(context, baseURL!, state().dm_cookie)
  const errors = watchErrors(page)
  await page.goto(state().review_path)
  await expect(page.getByTestId("deploy-blocked")).toContainText("未レビューの AI 支援要素が 1 件")
  await expect(page.getByTestId("deploy-submit")).toBeDisabled()
  expect(errors).toEqual([])
})

test("データマネジメント責任者: 行を選んで右のパネルで差し戻すと、チェックを消した次の改訂で差し戻しの記録を開く（DS-03 決定 13）", async ({
  page,
  context,
  baseURL,
}) => {
  await signIn(context, baseURL!, state().lead_cookie)
  const errors = watchErrors(page)
  await page.goto(`${state().review_path}#elements`)
  await expect(page.getByTestId("viewer-tab-elements")).toHaveAttribute("aria-selected", "true")
  const row = page.getByTestId("ai-row-check:EC.VS.004")
  await expect(row).toContainText("体重のソフトレンジ")
  await expect(row).toContainText("MCP で追加")
  await expect(row).toContainText("未レビュー")

  await row.click()
  const panel = page.getByTestId("review-panel")
  await expect(panel).toHaveAttribute("data-element", "check:EC.VS.004")
  await expect(panel).toContainText("VS.WEIGHT >= 30 and VS.WEIGHT <= 150")
  await expect(page.getByTestId("review-reject")).toBeDisabled()
  await page.getByTestId("review-reject-reason").fill("プロトコルにない範囲のため不要")
  await page.getByTestId("review-reject").click()

  // 差し戻すと次の改訂に移り、差し戻しの記録をパネルで開く（URL は #elements に直す）
  const from = state().review_path.split("/").pop()!
  const next = `r${Number(from.slice(1)) + 1}`
  await expect(page).toHaveURL(new RegExp(`/versions/${next}#elements$`))
  await expect(page.getByText(`差し戻して、前の内容に戻した改訂 ${next} を作りました。`)).toBeVisible()
  const record = page.getByTestId("review-panel")
  await expect(record).toHaveAttribute("data-element", "check:EC.VS.004")
  await expect(record.getByTestId("review-state")).toHaveText("差し戻し")
  await expect(record).toContainText("プロトコルにない範囲のため不要")
  await expect(page.getByTestId("ai-changes-count")).toContainText("未レビュー 0 件・差し戻し 1 件")

  // 次の改訂にはチェックがない（パネルを閉じてからタブを開く）
  await page.keyboard.press("Escape")
  await expect(record).toHaveCount(0)
  await page.getByTestId("viewer-tab-checks").click()
  await expect(page.getByTestId("spec-check-EC.VS.001")).toBeVisible()
  await expect(page.getByTestId("spec-check-EC.VS.004")).toHaveCount(0)
  expect(errors).toEqual([])
})
