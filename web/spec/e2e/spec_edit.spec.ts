// 画面編集（DS-03 決定 3・10、11.1。2026-12-12 のユーザーの選択）の通しのテスト。準備（edc:e2e:prepare）は、例の spec を入れた別の試験
// （edit_path。最新の下書き r1）を作る。DM が行の「編集」から右のパネルで体重のラベルと許容範囲・性別の選択肢・チェックの有効/無効を直して
// 「編集中」にため（再読み込みしても残る）、上の帯の「変更を確かめる」の窓で差分を見て変更理由を書いて適用すると、r2 の「変更点」に移る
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

test("DM: 行の「編集」で直して編集中にため、確かめの窓で適用すると次の改訂の変更点に移る", async ({ page, context, baseURL }) => {
  await signIn(context, baseURL!, state().dm_cookie)
  const errors = watchErrors(page)
  const r1 = state().edit_path
  const r2 = r1.replace(/r1$/, "r2")
  await page.goto(`${r1}#forms`)
  await page.getByTestId("spec-form-VS").click()

  // 項目: ラベルと許容範囲
  await page.getByTestId("edit-item:VS.WEIGHT").click()
  const panel = page.getByTestId("edit-panel")
  await expect(panel).toContainText("item:VS.WEIGHT")
  await expect(page.getByTestId("edit-put")).toBeDisabled()
  await page.getByTestId("edit-label-ja").fill("体重（kg）")
  await page.getByTestId("edit-range-min").fill("25")
  await page.getByTestId("edit-put").click()
  await expect(panel).toHaveCount(0)
  await expect(page.getByTestId("pending-item:VS.WEIGHT")).toBeVisible()
  await expect(page.getByTestId("edit-bar")).toContainText("編集中の直しが 1 件")

  // 再読み込みしても残る（その PC のブラウザ）。コードリストの選択肢を並べ替え（足す・消すはできない）、チェックを無効にする
  await page.reload()
  await page.getByTestId("viewer-tab-codelists").click()
  await expect(page.getByTestId("edit-bar")).toContainText("編集中の直しが 1 件")
  await page.getByTestId("edit-codelist:CL.SEX").click()
  await expect(page.getByTestId("edit-add-row")).toHaveCount(0)
  await page.getByTestId("edit-down-M").click()
  await page.getByTestId("edit-put").click()
  await page.getByTestId("viewer-tab-checks").click()
  await page.getByTestId("edit-check:EC.VS.001").click()
  await page.getByTestId("edit-active").uncheck()
  await page.getByTestId("edit-put").click()
  // Visit のフォームの並び（概要のタブの Visit × フォームの表の見出しの「編集」。2026-12-18）: スクリーニングを 同意取得 → 適格性確認 →
  // 患者背景 の順に
  await page.getByTestId("viewer-tab-overview").click()
  await page.getByTestId("edit-matrix-event:SCR").click()
  await page.getByTestId("edit-form-up-IE").click()
  await expect(page.getByTestId("edit-forms-order").getByTestId(/^edit-form-(IC|DM|IE)$/)).toHaveText([/同意取得/, /適格性/, /患者背景/])
  await page.getByTestId("edit-put").click()
  await expect(page.getByTestId("edit-bar")).toContainText("編集中の直しが 4 件")

  // 確かめの窓: 読める差分と変更理由。適用すると r2 の「変更点」へ
  await page.getByTestId("edit-check").click()
  const confirm = page.getByTestId("edit-confirm")
  await expect(confirm).toContainText("r1 → r2")
  await expect(confirm.getByTestId("spec-change-item:VS.WEIGHT")).toContainText("体重（kg）")
  // 許容範囲は前と後で同じ並び（min, max）。警告は増えたものだけを開いて出し、前からある警告は閉じてまとめる
  await expect(confirm.getByTestId("spec-change-item:VS.WEIGHT")).toContainText("min: 20, max: 250")
  await expect(confirm.getByTestId("spec-change-item:VS.WEIGHT")).toContainText("min: 25, max: 250")
  await expect(confirm.getByTestId("spec-warnings")).toHaveCount(0)
  await expect(confirm.getByTestId("spec-warnings-existing-toggle")).toHaveAttribute("aria-expanded", "false")
  // 選択肢の並びは前と後を読める形で出す
  await expect(confirm.getByTestId("spec-change-codelist:CL.SEX")).toContainText("選択肢の並び")
  await expect(confirm.getByTestId("spec-change-codelist:CL.SEX")).toContainText("M 男性, F 女性")
  await expect(confirm.getByTestId("spec-change-codelist:CL.SEX")).toContainText("F 女性, M 男性")
  await expect(confirm.getByTestId("spec-change-check:EC.VS.001")).toBeVisible()
  await expect(confirm.getByTestId("spec-change-event:SCR")).toContainText("フォームの並び")
  await expect(confirm.getByTestId("spec-change-event:SCR")).toContainText("IC, DM, IE, VS, ECOG")
  await expect(confirm.getByTestId("spec-change-event:SCR")).toContainText("IC, IE, DM, VS, ECOG")
  await expect(page.getByTestId("edit-confirm-apply")).toBeDisabled()
  await page.getByTestId("edit-confirm-reason").fill("画面編集の通しのテスト")
  await page.getByTestId("edit-confirm-apply").click()

  await expect(page).toHaveURL(new RegExp(`${r2}#changes$`))
  await expect(page.getByText("画面編集を適用して、改訂 r2 を作りました。")).toBeVisible()
  await expect(page.getByTestId("edit-bar")).toHaveCount(0)
  await expect(page.getByTestId("spec-change-item:VS.WEIGHT")).toBeVisible()
  await expect(page.getByTestId("spec-change-codelist:CL.SEX")).toBeVisible()
  expect(await page.evaluate(() => Object.keys(window.localStorage).filter((k) => k.startsWith("edc.spec_edits.")))).toEqual([])

  // 古い改訂（r1）には「編集」を出さない
  await page.goto(`${r1}#checks`)
  await expect(page.getByTestId("spec-check-EC.VS.001")).toBeVisible()
  await expect(page.getByTestId("edit-check:EC.VS.001")).toHaveCount(0)
  expect(errors).toEqual([])
})
