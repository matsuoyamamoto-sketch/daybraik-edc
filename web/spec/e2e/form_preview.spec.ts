// フォームのプレビュー（DS-03 11 章、URS-REL-003。2026-12-13 のユーザーの選択）の通しのテスト。準備（edc:e2e:prepare）の例の spec を入れた試験
// （edit_path。改訂 r1）の「フォーム」タブで「プレビュー」を開き、入力画面と同じ部品で値を入れると入力の誤りが出て、「チェックを試す」で
// クエリになるチェックが一覧と項目の下に出る。保存はしない。表型のグループも縦に並べる（2026-12-13 のユーザーの決定）
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = { dm_cookie: Cookie; edit_path: string }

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

test("フォームのタブの「プレビュー」で値を入れ、入力の誤りとチェックの判定を見る（保存しない）", async ({ page, context, baseURL }) => {
  await signIn(context, baseURL!, state().dm_cookie)
  const errors = watchErrors(page)
  await page.goto(`${state().edit_path}#forms`)
  await page.getByTestId("spec-form-VS").click()
  await page.getByTestId("preview-open").click()
  const modal = page.getByTestId("preview-modal")
  await expect(modal).toContainText("入れた値は保存しません")

  await modal.getByTestId("preview-VS_MAIN.1.SYSBP").fill("250")
  await modal.getByTestId("preview-VS_MAIN.1.DIABP").fill("500")
  await expect(modal.getByTestId("preview-VS_MAIN.1.DIABP-error")).toBeVisible() // 許容範囲の外は保存できない値

  await modal.getByTestId("preview-run-checks").click()
  await expect(modal.getByTestId("preview-check-EC.VS.001-1")).toContainText("クエリになる")
  await expect(modal.getByTestId("preview-check-EC.VS.003-1")).toContainText("空として判定した参照: VS.WEIGHT@SCR")
  await expect(modal.getByTestId("preview-VS_MAIN.1.SYSBP-check")).toBeVisible()

  await modal.getByTestId("preview-VS_MAIN.1.SYSBP").fill("120")
  await expect(modal.getByTestId("preview-checks-stale")).toBeVisible()
  await modal.getByTestId("preview-run-checks").click()
  await expect(modal.getByTestId("preview-check-EC.VS.001-1")).toContainText("合う")
  await expect(modal.getByTestId("preview-VS_MAIN.1.SYSBP-check")).toHaveCount(0)
  expect(errors).toEqual([])
})

test("表型（layout: table）のグループも項目を縦に並べ、入力欄が隣の項目に重ならない", async ({ page, context, baseURL }) => {
  await signIn(context, baseURL!, state().dm_cookie)
  await page.setViewportSize({ width: 1440, height: 900 })
  await page.goto(`${state().edit_path}#forms`)
  await page.getByTestId("spec-form-CM").click()
  await page.getByTestId("preview-open").click()
  const modal = page.getByTestId("preview-modal")
  await modal.getByTestId("preview-add-CM_MAIN").click()
  const boxes = []
  for (const oid of ["CMTRT", "CMINDC", "CMSTDAT"])
    boxes.push((await modal.locator(`[data-cell="preview-CM_MAIN.n1.${oid}"]`).boundingBox())!)
  for (let i = 1; i < boxes.length; i++) expect(boxes[i].y).toBeGreaterThanOrEqual(boxes[i - 1].y + boxes[i - 1].height) // 前の項目の下に並ぶ
})

test("日付不明を許す日付は文字の欄＋カレンダーで入れ、「月日は不明」は allow_unknown: month_day の項目だけ（DS-05 決定 9）", async ({
  page,
  context,
  baseURL,
}) => {
  await signIn(context, baseURL!, state().dm_cookie)
  const errors = watchErrors(page)
  await page.goto(`${state().edit_path}#forms`)

  // 併用薬の開始日（例の spec で allow_unknown: month_day）: 窓の中でカレンダーを開き、「月日は不明」で表示中の年が入る
  await page.getByTestId("spec-form-CM").click()
  await page.getByTestId("preview-open").click()
  const modal = page.getByTestId("preview-modal")
  await modal.getByTestId("preview-add-CM_MAIN").click()
  const start = "preview-CM_MAIN.n1.CMSTDAT"
  await modal.getByTestId(`${start}-calendar`).click()
  const picker = page.getByTestId(`${start}-picker`)
  await expect(picker).toBeVisible() // 窓の上に出る（重なって隠れない）
  await picker.getByTestId(`${start}-month-unknown`).click()
  await expect(modal.getByTestId(start)).toHaveValue(new RegExp(`^${new Date().getFullYear()}-UN-UN$`))
  await expect(picker).toBeHidden()
  await expect(modal.getByTestId(`${start}-error`)).toHaveCount(0) // 年だけでよい項目
  await page.keyboard.press("Escape")
  await expect(modal).toBeHidden()

  // 生年月日（省略時は日だけ）: 「月日は不明」を出さず、年だけは入力の誤り。カレンダーで日を選ぶと YYYY-MM-DD
  await page.getByTestId("spec-form-DM").click()
  await page.getByTestId("preview-open").click()
  const birth = "preview-DM_MAIN.1.BRTHDAT"
  await modal.getByTestId(birth).fill("1960")
  await expect(modal.getByTestId(`${birth}-error`)).toContainText("この項目は月まで入力してください")
  await modal.getByTestId(birth).fill("1960-05-UN")
  await expect(modal.getByTestId(`${birth}-error`)).toHaveCount(0)
  await modal.getByTestId(`${birth}-calendar`).click()
  const birthPicker = page.getByTestId(`${birth}-picker`)
  await expect(birthPicker.getByTestId(`${birth}-month-unknown`)).toHaveCount(0)
  await birthPicker.locator("button:not([data-outside])", { hasText: /^10$/ }).click()
  await expect(modal.getByTestId(birth)).toHaveValue("1960-05-10")
  expect(errors).toEqual([])
})
