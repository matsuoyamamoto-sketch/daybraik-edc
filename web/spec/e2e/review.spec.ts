// 電子署名・SDV・フリーズとロックの通しのテスト（DS-10。ユーザーの決定 2026-12-09。URS-ESG-001・003、URS-DAT-004、URS-LCK-002・004）:
// 責任医師が症例の詳細の署名のカードから署名し（最初はログイン ID とパスワード）、署名の画面でまとめて署名する（2 回目はパスワードだけ）。
// モニターは SDV の一覧からフォームを開いて項目を選んで記録し、同じ絞り込みの一覧へ戻る。DM がフォームをロックすると CRC は入力できず、
// DM の解除の申請をデータマネジメント責任者がフリーズとロックの画面で承認する
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = {
  cookie: Cookie
  dm_cookie: Cookie
  monitor_cookie: Cookie
  signer_cookie: Cookie
  lead_cookie: Cookie
  signer: { login: string; password: string }
  sign_subjects: string[]
  sign_subject_path: string
  signatures_path: string
  lock_form_path: string
  sdv_path: string
  locks_path: string
}

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

test("責任医師がカードから署名し、署名の画面でまとめて署名する（URS-ESG-001・003）", async ({ page, context, baseURL }) => {
  const s = state()
  const [first, second, third] = s.sign_subjects
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  await signIn(context, baseURL!, s.signer_cookie)

  // 症例の詳細の署名のカード → ダイアログ（署名者・意味・対象）→ 最初はログイン ID とパスワード
  await page.goto(s.sign_subject_path)
  const card = page.getByTestId("signature-card")
  await expect(card.getByTestId("signature-status")).toContainText("署名待ち")
  await card.getByTestId("signature-sign").click()
  const dialog = page.getByTestId("sign-dialog")
  await expect(dialog.getByTestId("sign-meaning")).not.toBeEmpty()
  await expect(dialog.getByTestId("sign-targets")).toContainText(first)
  await dialog.getByTestId("sign-login").fill(s.signer.login)
  await dialog.getByTestId("sign-password").fill("Wrong-Pass-000")
  await dialog.getByTestId("sign-submit").click()
  await expect(dialog.getByTestId("sign-error")).toBeVisible()
  await dialog.getByTestId("sign-password").fill(s.signer.password)
  await dialog.getByTestId("sign-submit").click()
  await expect(page.getByText("1 件に署名しました。")).toBeVisible()
  await expect(card.getByTestId("signature-status")).toContainText("署名済み")
  await expect(card.getByTestId("signature-current")).toContainText(/\d{4}-\d{2}-\d{2} \d{2}:\d{2}（Asia\/Tokyo）/)

  // 署名の画面: 2 例を選んでまとめて署名（同じセッションの 2 回目はパスワードだけ）
  await page.goto(s.signatures_path)
  await expect(page.getByTestId(`signature-row-${first}`)).toHaveCount(0) // 署名待ちの一覧には出ない
  await page.getByTestId(`signature-select-${second}`).check()
  await page.getByTestId(`signature-select-${third}`).check()
  await page.getByTestId("signatures-sign-selected").click()
  await expect(dialog.getByTestId("sign-targets")).toContainText(second)
  await expect(dialog.getByTestId("sign-targets")).toContainText(third)
  await expect(dialog.getByTestId("sign-login")).toHaveCount(0)
  await dialog.getByTestId("sign-password").fill(s.signer.password)
  await dialog.getByTestId("sign-submit").click()
  await expect(page.getByText("2 件に署名しました。")).toBeVisible()
  await expect(page.getByTestId(`signature-row-${second}`)).toHaveCount(0)
  await expect(page.getByTestId(`signature-row-${third}`)).toHaveCount(0)
  expect(errors).toEqual([])
})

test("モニターが SDV の一覧からフォームを開いて項目を記録し、同じ絞り込みの一覧へ戻る（URS-DAT-004）", async ({ page, context, baseURL }) => {
  const s = state()
  const no = s.sign_subjects[1]
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  await signIn(context, baseURL!, s.monitor_cookie)

  // 未了の一覧 → 適格性のフォーム（一覧へ戻るリンクが出る）
  await page.goto(`${s.sdv_path}?status=todo`)
  const row = () => page.getByTestId(`sdv-row-${no}`).filter({ hasText: "適格性" })
  await row().getByRole("link").first().click()
  await expect(page.getByTestId("sdv-back-to-list")).toBeVisible()
  const mark = page.getByTestId("IE_MAIN.1.IEYN-sdv")
  await expect(mark).toHaveAttribute("data-sdv", "pending")
  await expect(page.getByTestId("sdv-record-selected")).toBeDisabled()
  await page.getByTestId("IE_MAIN.1.IEYN-sdv-check").check()
  await page.getByTestId("sdv-record-selected").click()

  // 記録すると同じ絞り込みの一覧へ戻り、そのフォームは未了から消える（ユーザーの決定 2026-12-09）
  await expect(page.getByText("1 項目を SDV 済みにしました。")).toBeVisible()
  await expect(page).toHaveURL(`${baseURL}${s.sdv_path}?status=todo`)
  await expect(row()).toHaveCount(0)
  await page.goto(`${s.sdv_path}?status=done`)
  await expect(row()).toBeVisible()
  expect(errors).toEqual([])
})

test("DM がフォームをロックすると CRC は入力できず、解除の申請をデータマネジメント責任者が承認する（URS-LCK-002・004）", async ({ page, context, baseURL }) => {
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))

  // DM: フォームの画面のメニューからロック
  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto(s.lock_form_path)
  await page.getByTestId("lock-menu").click()
  await page.getByTestId("lock-apply-lock").click()
  await page.getByTestId("lock-reason").fill("データの固定（通しのテスト）")
  await page.getByTestId("lock-submit").click()
  await expect(page.getByText("ロックしました。")).toBeVisible()
  await expect(page.getByTestId("lock-banner")).toContainText("このフォームはロックされています")

  // CRC: ロックの帯が出て、保存も入力完了もできない
  await signIn(context, baseURL!, s.cookie)
  await page.goto(s.lock_form_path)
  await expect(page.getByTestId("lock-banner")).toBeVisible()
  await expect(page.getByTestId("form-save")).toHaveCount(0)
  await expect(page.getByTestId("form-save-complete")).toHaveCount(0)
  await expect(page.getByTestId("form-complete")).toHaveCount(0)
  // 閲覧の項目は使えない欄（薄い字）にせず、読むだけの欄で値を濃く出す（2026-12-13）
  const field = page.locator('input[data-readonly="true"]').first()
  await expect(field).toBeVisible()
  await expect(field).toBeEnabled()
  await expect(field).not.toBeEditable()
  expect(await field.evaluate((el) => getComputedStyle(el).opacity)).toBe("1")

  // DM: 解除の申請
  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto(s.lock_form_path)
  await page.getByTestId("lock-menu").click()
  await page.getByTestId("lock-request").click()
  await page.getByTestId("lock-reason").fill("転記の誤りを直すため（通しのテスト）")
  await page.getByTestId("lock-submit").click()
  await expect(page.getByText("ロックの解除を申請しました。承認する人にメールで知らせました。")).toBeVisible()
  await expect(page.getByTestId("lock-banner")).toContainText("解除を申請中")

  // データマネジメント責任者: フリーズとロックの画面で承認 → ロックが外れ、最近の決定に出る
  await signIn(context, baseURL!, s.lead_cookie)
  await page.goto(s.locks_path)
  // フリーズとロックの違いの説明（2026-12-14）
  const diff = page.getByTestId("locks-diff")
  await expect(diff).toContainText("フリーズとロックの違い")
  await expect(diff.getByRole("row").filter({ hasText: "クエリの発行・回答・クローズ" })).toContainText(/できる.*できない/)
  const request = page.getByTestId("locks-pending").getByRole("row").filter({ hasText: s.sign_subjects[1] })
  await expect(request).toContainText("転記の誤りを直すため")
  await request.getByTestId("locks-approve").click()
  await page.getByTestId("locks-text").fill("申請の内容を確認した（通しのテスト）")
  await page.getByTestId("locks-submit").click()
  await expect(page.getByText("申請を承認し、ロックを解除しました。")).toBeVisible()
  await expect(page.getByTestId("locks-decided")).toContainText("承認")

  await signIn(context, baseURL!, s.cookie)
  await page.goto(s.lock_form_path)
  await expect(page.getByTestId("lock-banner")).toHaveCount(0)
  await expect(page.getByTestId("form-save").or(page.getByTestId("form-save-complete"))).toBeVisible()
  expect(errors).toEqual([])
})
