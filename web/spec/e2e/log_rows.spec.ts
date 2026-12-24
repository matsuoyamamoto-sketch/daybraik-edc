// ログ形式（繰り返しグループ）の行のしぼり込みとたたみ（DS-05 13 章。2026-12-13 のユーザーの選択）の通しのテスト。準備（edc:e2e:prepare）は
// 2 例目の随時記録に有害事象 6 行と、5 行目の事象名へのモニターのクエリを作る。施設の担当者が、たたんだ行の要約（spec の summary_items）を見て、
// クエリのある行・文字でしぼり、クエリの一覧の「フォームを開く」と同じ ?query= で来るとその行が開いて項目が目立つ。
// 併用薬の「継続」（control: checkbox）はチェック 1 つで入力でき、保存すると 1 番目の選択肢（はい）になる。
// log の Visit のフォームは行（1 事象）ごとに一時保存・入力完了・取り消しを行い、1 行を保存してもほかの行の未保存の入力は残る（DS-05 決定 12）
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = { cookie: Cookie; ae_path: string; cm_path: string; ae_query: number }

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

function watchErrors(page: Page): string[] {
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(`pageerror: ${e.message}`))
  page.on("console", (m) => {
    if (m.type() === "error" && /Content Security Policy|Refused to/.test(m.text())) errors.push(`csp: ${m.text()}`)
  })
  return errors
}

const signIn = async (context: BrowserContext, baseURL: string) =>
  context.addCookies([{ ...state().cookie, domain: new URL(baseURL).hostname, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])

test("有害事象: 保存済みの行はたたんで要約を出し、クエリのある行・文字でしぼる。クエリから来るとその行を開いて項目を目立たせる", async ({
  page,
  context,
  baseURL,
}) => {
  await signIn(context, baseURL!)
  const errors = watchErrors(page)
  const s = state()
  await page.goto(s.ae_path)
  const rows = page.locator("[data-testid^='row-AE_MAIN-']")
  await expect(rows).toHaveCount(6)
  await expect(page.getByTestId("row-summary-AE_MAIN-1")).toHaveText(/^発熱 ｜ \d{4}-\d{2}-\d{2} ｜ Grade 1$/) // 事象名・発現日・最悪 Grade
  await expect(page.getByTestId("AE_MAIN.1.AETERM")).toHaveCount(0) // たたんでいる
  await expect(page.getByTestId("row-queries-AE_MAIN-5")).toHaveText("クエリ 1")

  await page.getByTestId("rows-filter-AE_MAIN").getByText("クエリ 1").click()
  await expect(rows).toHaveCount(1)
  await expect(page.getByTestId("rows-count-AE_MAIN")).toHaveText("6 行中 1 行")
  await page.getByTestId("rows-filter-AE_MAIN").getByText("すべて 6").click()
  await page.getByTestId("rows-search-AE_MAIN").fill("頭痛")
  await expect(rows).toHaveCount(1)
  await expect(page.getByTestId("row-summary-AE_MAIN-3")).toContainText("頭痛")
  await page.getByTestId("rows-search-AE_MAIN").fill("")
  await page.getByTestId("row-toggle-AE_MAIN-2").click()
  await expect(page.getByTestId("AE_MAIN.2.AETERM")).toHaveValue("悪心")
  await page.getByRole("button", { name: "行を追加" }).click()
  await expect(page.getByTestId("AE_MAIN.n1.AETERM")).toBeVisible() // 新しい行は開いて出す
  await expect(page.getByTestId("row-missing-AE_MAIN-n1")).toHaveText(/^未入力 \d+$/) // 未入力の必須項目は誤り・警告と別の印
  await expect(page.getByTestId("row-problems-AE_MAIN-n1")).toHaveCount(0)

  // クエリの一覧の「フォームを開く」と同じ入口: 5 行目を開き、事象名を目立たせて画面に入れる
  await page.goto(`${s.ae_path}?query=${s.ae_query}`)
  await expect(page.getByText("保存していない入力があります")).toHaveCount(0)
  const cell = page.locator("[data-cell='AE_MAIN.5.AETERM']")
  await expect(cell).toHaveAttribute("data-highlight", "true")
  await expect(cell).toBeInViewport()
  await expect(page.getByTestId("AE_MAIN.1.AETERM")).toHaveCount(0)
  await expect(page.getByRole("dialog")).toContainText("発疹の部位を原資料でご確認ください。")
  expect(errors).toEqual([])
})

test("併用薬の「継続」（control: checkbox）はチェック 1 つで入力し、保存すると「はい」になる", async ({ page, context, baseURL }) => {
  await signIn(context, baseURL!)
  const errors = watchErrors(page)
  await page.goto(state().cm_path)
  await page.getByRole("button", { name: "行を追加" }).click()
  await page.getByTestId("CM_MAIN.n1.CMTRT").fill("アセトアミノフェン")
  await page.getByTestId("CM_MAIN.n1.CMONGO-box").check()
  await page.getByTestId("row-save-CM_MAIN-n1").click() // 行ごとの一時保存（DS-05 決定 12）
  await expect(page.getByText("行 1 を一時保存しました。")).toBeVisible()
  await expect(page.getByTestId("row-summary-CM_MAIN-1")).toContainText("アセトアミノフェン")
  await expect(page.getByTestId("CM_MAIN.1.CMONGO-box")).toBeChecked() // 保存した行は開いたまま
  expect(errors).toEqual([])
})

test("有害事象は行（1 事象）ごとに一時保存・入力完了・取り消し。1 行を保存してもほかの行の未保存の入力は残る（DS-05 決定 12）", async ({
  page,
  context,
  baseURL,
}) => {
  await signIn(context, baseURL!)
  const errors = watchErrors(page)
  await page.goto(state().ae_path)
  await expect(page.getByTestId("form-row-level")).toBeVisible()
  await expect(page.getByTestId("form-save")).toHaveCount(0) // 下のボタンは出さない
  await expect(page.getByTestId("form-complete")).toHaveCount(0)
  await expect(page.getByTestId("row-status-AE_MAIN-2")).toHaveText("入力中")

  // 行 1 を直したまま、行 2 だけを一時保存する
  await page.getByTestId("row-toggle-AE_MAIN-1").click()
  await page.getByTestId("row-toggle-AE_MAIN-2").click()
  await page.getByTestId("AE_MAIN.1.AETERM").fill("発熱（38 度）")
  await expect(page.getByTestId("AE_MAIN.1.AETERM-reason")).toHaveCount(0) // 一度も入力完了にしていない行は理由が要らない（DS-05 決定 13）
  const row2 = (item: string) => page.locator(`[data-cell='AE_MAIN.2.${item}']`)
  await row2("AESER").getByLabel("いいえ").check()
  await row2("AEREL").getByLabel("関連あり").check()
  await page.getByTestId("row-save-AE_MAIN-2").click()
  await expect(page.getByText("行 2 を一時保存しました。")).toBeVisible()
  await expect(page.getByTestId("AE_MAIN.1.AETERM")).toHaveValue("発熱（38 度）")
  await expect(page.getByTestId("row-save-AE_MAIN-2")).toBeDisabled()

  // 行 2 を入力完了にする（チェックに合わない値があれば、クエリになる件数を確かめてから）
  await page.getByTestId("row-complete-AE_MAIN-2").click()
  const confirm = page.getByTestId("form-complete-confirm")
  const done = page.getByText(/行 2 を入力完了にしました。/)
  await expect(done.or(confirm)).toBeVisible()
  if (await confirm.isVisible()) await confirm.click()
  await expect(done).toBeVisible()
  await expect(page.getByTestId("row-status-AE_MAIN-2")).toHaveText("入力完了")
  await expect(page.getByTestId("row-completed-AE_MAIN-2")).toBeVisible()
  await expect(page.getByTestId("AE_MAIN.1.AETERM")).toHaveValue("発熱（38 度）")

  // 入力中の行でしぼる（未保存の入力のある行 1 は入力中なので出る）。クエリの行でしぼると、未保存の行 1 も隠れて数を出す
  await page.getByTestId("rows-filter-AE_MAIN").getByText("入力中の行 5").click()
  await expect(page.getByTestId("row-AE_MAIN-2")).toHaveCount(0)
  await expect(page.getByTestId("row-AE_MAIN-1")).toBeVisible()
  await page.getByTestId("rows-filter-AE_MAIN").getByText("クエリ 1").click()
  await expect(page.getByTestId("row-AE_MAIN-1")).toHaveCount(0)
  await expect(page.getByTestId("rows-hidden-unsaved-AE_MAIN")).toHaveText("保存していない入力のある行が 1 行、しぼり込みで隠れています。")
  await page.getByTestId("rows-filter-AE_MAIN").getByText("すべて 6").click()

  // 行 2 の入力完了を理由を付けて取り消す
  await page.getByTestId("row-reopen-AE_MAIN-2").click()
  await page.getByLabel("取り消しの理由").fill("SDV で誤りを確認")
  await page.getByTestId("reopen-submit").click()
  await expect(page.getByText("行 2 の入力完了を取り消し、入力中に戻しました。")).toBeVisible()
  await expect(page.getByTestId("row-status-AE_MAIN-2")).toHaveText("入力中")
  await expect(page.getByTestId("AE_MAIN.1.AETERM")).toHaveValue("発熱（38 度）")
  // 取り消して入力中に戻した行は、値の変更に理由が要る
  await page.getByTestId("AE_MAIN.2.AETERM").fill("悪心（軽度）")
  await expect(page.getByTestId("AE_MAIN.2.AETERM-reason")).toBeVisible()
  expect(errors).toEqual([])
})
