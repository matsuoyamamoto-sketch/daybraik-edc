// spec のビューアーとサイドバーの「Claude Code を開く」（DS-03 決定 6・7）の通しのテスト。準備（edc:e2e:prepare）は、例の spec の
// 年齢のラベルと自動計算を変えた改訂（r2）を作る。DM のセッションで版の詳細を開き、タブ（概要・フォーム・コードリスト・チェック・変更点・
// AI の変更とレビュー）を確かめる。Claude Code のボタンは、窓で作業フォルダを確かめ、受け付けないフォルダでは開かず、開くリンクの形だけを確かめる（実際には開かない）
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = { dm_cookie: Cookie; cookie: Cookie; viewer_path: string; subjects_path: string; queries_path: string; study: string }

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

test.beforeEach(async ({ context, baseURL }, testInfo) => {
  if (!testInfo.title.startsWith("CRC")) await signIn(context, baseURL!, state().dm_cookie)
})

test("版の詳細のビューアー: Visit × フォーム、項目の表の読める式、変更点の前と後（DS-03 決定 7）", async ({ page }) => {
  const errors = watchErrors(page)
  await page.goto(state().viewer_path)
  await expect(page.getByTestId("viewer-tab-info")).toHaveAttribute("aria-selected", "true")

  await page.getByTestId("viewer-tab-overview").click()
  await expect(page).toHaveURL(/#overview$/)
  const matrix = page.getByTestId("spec-matrix")
  await expect(matrix.getByRole("row").filter({ hasText: "患者背景" })).toContainText("●")

  await page.getByTestId("viewer-tab-forms").click()
  await page.getByTestId("spec-form-DM").click()
  const age = page.getByTestId("spec-item-DM.AGE")
  await expect(age).toContainText("年齢")
  await expect(age).toContainText("「同意取得・同意取得日」 の時点の満年齢（生年月日 「生年月日」）")
  await expect(age).toContainText("age(DM.BRTHDAT, IC.DSSTDAT) + 1")

  await page.getByTestId("viewer-tab-codelists").click()
  await expect(page.getByTestId("spec-codelist-CL.NY")).toContainText("いいえ")

  await page.getByTestId("viewer-tab-checks").click()
  await expect(page.getByTestId("spec-check-EC.DM.001")).toContainText("「年齢」 ≥ 18")

  await page.getByTestId("viewer-tab-changes").click()
  const change = page.getByTestId("spec-change-item:DM.AGE")
  await expect(change).toContainText("再チェック")
  await expect(change).toContainText("年齢（同意取得時） / Age at Consent")
  await expect(change).toContainText("age(DM.BRTHDAT, IC.DSSTDAT) + 1")

  // AI の変更とレビュー: AI の要素（例の spec で origin が ai の項目。UAT 展開の前にレビュー済み）を読める名前と、作った改訂・人・経路で出す。
  // この改訂は最新でないので、最新の改訂へのリンクを出す
  await page.getByTestId("viewer-tab-elements").click()
  const irr = page.getByTestId("ai-row-item:AE.AEIRR")
  await expect(irr).toContainText("AEIRR インフュージョンリアクション")
  await expect(irr).toContainText("r1 で")
  await expect(irr).toContainText("レビュー済み")
  await expect(page.getByTestId("not-latest")).toBeVisible()

  // 再読み込みしても同じタブを開く
  await page.reload()
  await expect(page.getByTestId("viewer-tab-elements")).toHaveAttribute("aria-selected", "true")
  expect(errors).toEqual([])
})

test("サイドバーの「Claude Code を開く」は、押すたびに作業フォルダを確かめる（DS-03 決定 6）", async ({ page }) => {
  const errors = watchErrors(page)
  await page.goto(state().viewer_path)
  // DM には出す（AI の下書きの権限がある）。MCP の接続はヘッダーの利用者のメニューの中（段階 24-2）
  await page.getByTestId("user-menu").click()
  await expect(page.getByRole("menuitem", { name: "MCP の接続" })).toBeVisible()
  await page.keyboard.press("Escape")
  await expect(page.getByRole("menu")).toBeHidden()
  await page.getByTestId("claude-code").click()
  const dialog = page.getByRole("dialog")
  // この環境の MCP の名前と登録のコマンド（環境ごとに登録・認可を分ける。2026-12-13）
  await expect(dialog.getByTestId("mcp-server-name")).toHaveText("edc-dev")
  await expect(dialog.getByTestId("mcp-server-command")).toContainText("claude mcp add --transport http")
  const folder = dialog.getByRole("textbox")
  await folder.fill("C:\\work\\..\\other")
  await dialog.getByRole("link", { name: "開く", exact: true }).click()
  await expect(dialog).toContainText("絶対パス")
  await expect(dialog).toBeVisible() // 受け付けないフォルダでは開かない

  await folder.fill("C:\\work\\study")
  await expect(dialog.getByRole("link", { name: "開く", exact: true })).toHaveAttribute("href", "edc-claude://open?mcp=edc-dev&cwd=C%3A%5Cwork%5Cstudy")
  await expect(dialog.getByRole("link", { name: "起動用プログラムを使わずに開く" })).toHaveAttribute("href", "claude-cli://open?cwd=C%3A%5Cwork%5Cstudy")
  await dialog.getByRole("button", { name: "キャンセル" }).click()
  await expect(dialog).toBeHidden()
  expect(errors).toEqual([])
})

test("CRC には「Claude Code を開く」と「MCP の接続」を出さない（AI の下書きの権限がない。DS-08 決定 12）", async ({
  page,
  context,
  baseURL,
}) => {
  const errors = watchErrors(page)
  await signIn(context, baseURL!, state().cookie)
  await page.goto(state().subjects_path)
  await expect(page.getByRole("heading", { level: 2 }).first()).toBeVisible()
  await expect(page.getByTestId("claude-code")).toHaveCount(0)
  await page.getByTestId("user-menu").click()
  await expect(page.getByRole("menuitem", { name: "アカウント" })).toBeVisible()
  await expect(page.getByRole("menuitem", { name: "MCP の接続" })).toHaveCount(0)
  expect(errors).toEqual([])
})

test("サイドバーは 5 つの見出しと試験の欄で、アイコンの列にたたむと画面を移っても読み直しても覚えている（段階 24-2）", async ({ page }) => {
  const errors = watchErrors(page)
  const s = state()
  await page.goto(s.subjects_path)
  const nav = page.getByRole("navigation")
  await expect(nav.getByTestId("nav-study")).toContainText(s.study)
  await expect(nav.getByTestId("nav-study")).toContainText("実施中")
  // 淡い字（試験名）は #5F6B7A（段階 24-5。Mantine の既定の #868E96 より濃い）
  await expect(nav.getByTestId("nav-study").locator(".mantine-Text-root").last()).toHaveCSS("color", "rgb(95, 107, 122)")
  for (const heading of ["試験とデータ", "確認と承認", "割付", "準備と運用", "出力と監査", "全体"]) await expect(nav.getByText(heading, { exact: true })).toBeVisible()
  await expect(nav).toHaveCSS("width", "248px")

  await page.getByTestId("nav-toggle").click()
  await expect(nav).toHaveCSS("width", "64px")
  await expect(nav.getByText("試験とデータ", { exact: true })).toHaveCount(0) // 見出しと試験の欄は出さない
  await expect(nav.getByTestId("nav-study")).toHaveCount(0)
  // たたんでも一番上に試験の印。マウスを重ねると試験 ID・試験名・状態（段階 24-4）
  const mark = nav.getByTestId("nav-study-mark")
  await expect(mark).toHaveAttribute("aria-label", new RegExp(`^${s.study} .+（実施中）$`))
  await mark.hover()
  // 直前に押した「たたむ」のボタンの吹き出しが閉じきる前に出ることがあるため、試験の印の吹き出しを名前で探す
  await expect(page.getByRole("tooltip", { name: new RegExp(`^${s.study} `) })).toBeVisible()
  await expect(page.getByTestId("claude-code")).toBeVisible() // アイコンだけのボタン
  await nav.getByRole("link", { name: "クエリ", exact: true }).click() // 名前は読み上げの名前に残す
  await expect(page).toHaveURL(new RegExp(`${s.queries_path}(\\?|$)`))
  await expect(nav).toHaveCSS("width", "64px")
  await page.reload()
  await expect(nav).toHaveCSS("width", "64px")

  await page.getByTestId("nav-toggle").click()
  await expect(nav).toHaveCSS("width", "248px")
  await expect(nav.getByText("試験とデータ", { exact: true })).toBeVisible()
  await expect(nav.getByTestId("nav-study-mark")).toHaveCount(0)
  expect(errors).toEqual([])
})
