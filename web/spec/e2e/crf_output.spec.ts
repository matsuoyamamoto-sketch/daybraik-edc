// 版の「出力」（DS-03 決定 11。2026-12-13 のユーザーの選択）の通しのテスト。DM のセッションで版の詳細（viewer_path）を開き、右上の
// 「出力」から CRF 仕様書（Excel）をダウンロードし、「CRF 見本・aCRF…」の窓で CRF 見本を新しいタブで開き（入力画面と同じ部品で描く
// 画面。2026-12-13 のユーザーの決定）、aCRF（CDASH の変数）の PDF をサーバで作ってダウンロードする（同じ画面をサーバの Chromium が描く）。
// aCRF は CDASH の変数だけ（SDTM の aCRF は出さない）
import { readFileSync } from "node:fs"
import { expect, test, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = { dm_cookie: Cookie; viewer_path: string; subjects_path: string }

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

function watchErrors(page: Page): string[] {
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(`pageerror: ${e.message}`))
  page.on("console", (m) => {
    if (m.type() === "error" && /Content Security Policy|Refused to/.test(m.text())) errors.push(`csp: ${m.text()}`)
  })
  return errors
}

test("DM: 版の「出力」から CRF 仕様書（Excel）・CRF 見本の HTML（新しいタブ）・aCRF（CDASH）の PDF を出す", async ({
  page,
  context,
  baseURL,
}) => {
  const s = state()
  await context.addCookies([
    { ...s.dm_cookie, domain: new URL(baseURL!).hostname, path: "/", secure: true, httpOnly: true, sameSite: "Lax" },
  ])
  const errors = watchErrors(page)
  await page.goto(s.viewer_path)
  const label = s.viewer_path.split("/").pop()!

  // CRF 仕様書（Excel）
  await page.getByTestId("output-menu").click()
  const [xlsx] = await Promise.all([page.waitForEvent("download"), page.getByTestId("output-crf-spec").click()])
  expect(xlsx.suggestedFilename()).toMatch(new RegExp(`_CRF仕様書_${label}\\.xlsx$`))
  const head = readFileSync((await xlsx.path())!).subarray(0, 2).toString("latin1")
  expect(head).toBe("PK") // xlsx は zip

  // CRF 仕様書（PDF・提出用。サーバの LibreOffice で Excel を PDF にする）
  await page.getByTestId("output-menu").click()
  const [specPdf] = await Promise.all([page.waitForEvent("download"), page.getByTestId("output-crf-spec-pdf").click()])
  expect(specPdf.suggestedFilename()).toMatch(new RegExp(`_CRF仕様書_${label}\\.pdf$`))
  expect(readFileSync((await specPdf.path())!).subarray(0, 5).toString("latin1")).toBe("%PDF-")
  await expect(page.getByText("PDF をダウンロードしました。")).toBeVisible()

  // CRF 見本の HTML を新しいタブで（フォームを 1 つ選ぶ）
  await page.getByTestId("output-menu").click()
  await page.getByTestId("output-crf-sample").click()
  const modal = page.getByTestId("crf-sample-modal")
  await expect(modal.getByText("施設が入力する形の見本です。")).toBeVisible()
  await modal.getByTestId("crf-forms-pick").check()
  await expect(modal.getByTestId("crf-submit")).toBeDisabled()
  await modal.getByTestId("crf-forms").click()
  await page.getByRole("option", { name: "患者背景 (DM)" }).click()
  const [tab] = await Promise.all([context.waitForEvent("page"), modal.getByTestId("crf-submit").click()])
  const tabErrors = watchErrors(tab)
  await tab.waitForLoadState()
  await expect(tab.locator("html")).toHaveAttribute("data-crf-ready", "1")
  await expect(tab.locator("h1")).toHaveText("CRF 見本")
  await expect(tab.getByTestId("crf-cover-table")).toContainText("EDC の版")
  await expect(tab.locator('[data-testid^="crf-form-"]')).toHaveCount(1)
  await expect(tab.getByTestId("crf-form-DM")).toContainText("患者背景")
  await expect(tab.getByTestId("crf-item-DM.SEX").getByRole("radio")).toHaveCount(2) // 入力画面と同じラジオ
  await expect(tab.getByTestId("crf-item-DM.AGE")).toContainText("自動計算")
  await expect(tab.getByTestId("crf-form-DM").getByText("未実施")).toHaveCount(2) // 生年月日・性別（自動計算の年齢にはない）
  expect(tabErrors).toEqual([])
  await tab.close()

  // aCRF（CDASH の変数）の PDF（サーバで作る）
  await page.getByTestId("output-menu").click()
  await page.getByTestId("output-crf-sample").click()
  await modal.getByText("aCRF（CDASH の変数）").click()
  await expect(modal.getByText(/項目に CDASH の変数/)).toBeVisible()
  await modal.getByText("PDF（ダウンロード）").click()
  const [pdf] = await Promise.all([page.waitForEvent("download"), modal.getByTestId("crf-submit").click()])
  expect(pdf.suggestedFilename()).toMatch(new RegExp(`_aCRF-CDASH_${label}\\.pdf$`))
  expect(readFileSync((await pdf.path())!).subarray(0, 5).toString("latin1")).toBe("%PDF-")
  await expect(modal).toBeHidden()

  expect(errors).toEqual([])
})

test("aCRF: CDASH の変数の注釈は途中で改行せず、「未実施」も 1 行のまま（2026-12-21 のユーザーの指摘「ECOG101 とかが改行される」）", async ({
  page,
  context,
  baseURL,
}) => {
  const s = state()
  await context.addCookies([
    { ...s.dm_cookie, domain: new URL(baseURL!).hostname, path: "/", secure: true, httpOnly: true, sameSite: "Lax" },
  ])
  // 選択肢の長いラジオが横に並ぶ ECOG PS がある版（通しのテストの試験の r1）。PDF も同じ画面をサーバの Chromium が描く
  await page.goto(`${s.subjects_path.replace(/\/subjects$/, "/versions/r1")}/crf?kind=cdash&lang=ja&out=html`)
  await expect(page.locator("html")).toHaveAttribute("data-crf-ready", "1")
  await expect(page.getByTestId("crf-ann-ECOG.ECOG101")).toHaveText("ECOG101")
  expect(await page.locator(".crf-ann").count()).toBeGreaterThan(40)
  // 前は選択肢の横並びに押されて注釈の箱が縮み、ECOG101・IETESTCD・DSDECOD・AETOXGR が 1〜2 字ずつ折れた
  const wrapped = await page
    .locator(".crf-ann")
    .evaluateAll((els) =>
      els.filter((el) => el.getBoundingClientRect().height > parseFloat(getComputedStyle(el).lineHeight) * 1.5).map((el) => el.textContent),
    )
  expect(wrapped).toEqual([])
  const notDone = (await page.getByTestId("crf-item-ECOG.ECOG101").getByText("未実施", { exact: true }).boundingBox())!
  expect(notDone.width).toBeGreaterThan(notDone.height) // 1 字ずつ縦に折れていない
})
