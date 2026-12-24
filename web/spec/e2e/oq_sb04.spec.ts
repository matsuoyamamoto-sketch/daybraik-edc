// OQ-SB-04（DS-14 4.4。段階 21 の 21-3。2026-12-20 のユーザーの決定）: 架空の試験 EX-001 の spec を UAT に展開した試験 E2F（準備
// edc:e2e:prepare。試験 OID だけを書き換えたもの）で、DM が版の詳細の「出力」→「CRF 見本・aCRF…」の窓から、OQ の文どおりの 6 つ
//   CRF 見本（1 フォーム: 有害事象・一式）× 日本語・英語、aCRF（CDASH の変数。一式）× 日本語・英語
// を、それぞれ HTML（新しいタブ）と PDF（ダウンロード）で出す。HTML で表紙（試験 ID・プロトコルの版・spec の版・EDC の版・出力日時）・
// Visit × フォームの表・フォームの数・注釈（aCRF はすべての項目に CDASH の変数、見本はなし）・言語を見て、PDF はファイル名と
// ページの数（表紙・表の後、フォームごとに改ページ）を確かめる。
// PDF の中身（サーバの Chromium が印刷する直前の画面）と spec の全要素の突き合わせは RSpec spec/requests/crf_pdf_spec.rb
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext, type Locator, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type Sb04 = { study: string; version_path: string; dm_cookie: Cookie }
type Case = { kind: "blank" | "cdash"; lang: "ja" | "en"; forms: "AE" | null }

const state = (): Sb04 => (JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as { oq_sb04: Sb04 }).oq_sb04

const FORMS = 16 // EX-001 のフォームの数
const ITEMS = 84 // EX-001 の項目の数（aCRF はすべてに CDASH の変数）
const AE_ITEMS = 16 // 有害事象のフォームの項目の数
const TITLES = { blank: { ja: "CRF 見本", en: "Blank CRF" }, cdash: { ja: "注釈付き CRF（CDASH）", en: "Annotated CRF (CDASH)" } }
const COVER = {
  ja: ["プロトコル", "スペック版", "EDC の版", "出力日時"],
  en: ["Protocol", "Spec version", "EDC version", "Generated"],
}
const CASES: Case[] = [
  { kind: "blank", lang: "ja", forms: "AE" },
  { kind: "blank", lang: "en", forms: "AE" },
  { kind: "blank", lang: "ja", forms: null },
  { kind: "blank", lang: "en", forms: null },
  { kind: "cdash", lang: "ja", forms: null },
  { kind: "cdash", lang: "en", forms: null },
]

function watchErrors(page: Page): string[] {
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(`pageerror: ${e.message}`))
  page.on("console", (m) => {
    if (m.type() === "error" && /Content Security Policy|Refused to/.test(m.text())) errors.push(`csp: ${m.text()}`)
  })
  return errors
}

// 版の詳細を開き直して（窓の選択を既定に戻す）、窓で種類・言語・形式・フォームを選ぶ
async function choose(page: Page, versionPath: string, c: Case, format: "html" | "pdf"): Promise<Locator> {
  await page.goto(versionPath)
  await page.getByTestId("output-menu").click()
  await page.getByTestId("output-crf-sample").click()
  const modal = page.getByTestId("crf-sample-modal")
  await expect(modal.getByTestId("crf-submit")).toBeVisible() // 窓の外枠（Mantine の root）は大きさを持たないため、中のボタンで
  if (c.kind === "cdash") await modal.getByText("aCRF（CDASH の変数）").click()
  if (c.lang === "en") await modal.getByText("英語").click()
  if (format === "pdf") await modal.getByText("PDF（ダウンロード）").click()
  if (c.forms) {
    await modal.getByTestId("crf-forms-pick").check()
    await modal.getByTestId("crf-forms").click()
    await page.getByRole("option", { name: "有害事象 (AE)" }).click()
  } else {
    await expect(modal.getByTestId("crf-forms-all")).toBeChecked()
    await expect(modal.getByText(`すべて（${FORMS} フォーム）`)).toBeVisible()
  }
  return modal
}

async function checkHtml(context: BrowserContext, page: Page, s: Sb04, c: Case) {
  const modal = await choose(page, s.version_path, c, "html")
  const [tab] = await Promise.all([context.waitForEvent("page"), modal.getByTestId("crf-submit").click()])
  const errors = watchErrors(tab)
  await tab.waitForLoadState()
  const forms = c.forms ? 1 : FORMS
  await expect(tab.locator("html")).toHaveAttribute("data-crf-ready", "1")
  await expect(tab).toHaveURL(new RegExp(`kind=${c.kind}&lang=${c.lang}&out=html`))
  await expect(tab.locator("h1")).toHaveText(TITLES[c.kind][c.lang])

  // 表紙（URS-CRF-013）: プロトコルの番号と版・試験 ID・spec の版・EDC の版・出力日時
  const rows = tab.getByTestId("crf-cover-table").locator("tr")
  const [protocol, spec, edc, generated] = COVER[c.lang]
  await expect(rows).toHaveCount(5)
  await expect(rows.nth(0)).toHaveText(`${protocol}EX-001 v1.0 (2026-11-01)`)
  await expect(rows.nth(1)).toHaveText(`Study OID${s.study}`)
  await expect(rows.nth(2)).toHaveText(`${spec}0.1`)
  await expect(rows.nth(3)).toHaveText(`${edc}u1`)
  await expect(rows.nth(4)).toHaveText(new RegExp(`^${generated}\\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2}$`))

  // Visit × フォームの表と、選んだフォーム（URS-CRF-012）
  await expect(tab.locator('[data-testid^="crf-soa-"]')).toHaveCount(forms)
  await expect(tab.locator('section[data-testid^="crf-form-"]')).toHaveCount(forms)
  const ae = tab.getByTestId("crf-form-AE")
  await expect(ae.locator("h3")).toHaveText(c.lang === "ja" ? "有害事象" : "Adverse Events")
  await expect(tab.getByTestId("crf-item-AE.AESER")).toContainText(c.lang === "ja" ? "重篤" : "Serious")

  // aCRF（URS-CRF-011）: すべての項目に CDASH の変数、選択肢にコード、データセット。見本は注釈なし
  const annotations = tab.locator('[data-testid^="crf-ann-"]')
  if (c.kind === "cdash") {
    await expect(annotations).toHaveCount(ITEMS)
    await expect(tab.getByTestId("crf-ann-AE.AESER")).toHaveText("AESER")
    await expect(tab.getByTestId("crf-item-AE.AESER")).toContainText(c.lang === "ja" ? "はい (Y)" : "Yes (Y)")
    await expect(tab.getByTestId("crf-dataset-AE")).toHaveText("AE")
  } else {
    await expect(annotations).toHaveCount(0)
    await expect(tab.locator(".crf-ann")).toHaveCount(0)
    await expect(tab.locator('[data-testid^="crf-item-AE."]')).toHaveCount(AE_ITEMS)
  }

  // 英語版は日本語の文字・区切りがない（SDTM はどちらにもない）
  const text = await tab.locator("body").innerText()
  if (c.lang === "en") expect(text).not.toMatch(/[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}・｜]/u)
  expect(text).not.toContain("SDTM")
  expect(errors).toEqual([])
  await tab.close()
}

async function checkPdf(page: Page, s: Sb04, c: Case) {
  const modal = await choose(page, s.version_path, c, "pdf")
  const [download] = await Promise.all([page.waitForEvent("download"), modal.getByTestId("crf-submit").click()])
  expect(download.suggestedFilename()).toBe(`${s.study}_${c.kind === "cdash" ? "aCRF-CDASH" : "CRF見本"}_u1.pdf`)
  const pdf = readFileSync((await download.path())!).toString("latin1")
  expect(pdf.startsWith("%PDF-")).toBe(true)
  // 表紙・Visit × フォームの表の後、フォームごとに改ページ（長いフォームは 2 ページ以上）
  const pages = pdf.match(/\/Type\s*\/Page\b/g)?.length ?? 0
  expect(pages).toBeGreaterThanOrEqual(2 + (c.forms ? 1 : FORMS))
  await expect(modal).toBeHidden()
}

test("OQ-SB-04: CRF 見本（1 フォーム・一式）と aCRF（CDASH の注釈。一式）を、日本語と英語の HTML・PDF で出す（URS-CRF-011〜013）", async ({
  page,
  context,
  baseURL,
}) => {
  test.setTimeout(240_000)
  const s = state()
  await context.addCookies([
    { ...s.dm_cookie, domain: new URL(baseURL!).hostname, path: "/", secure: true, httpOnly: true, sameSite: "Lax" },
  ])
  const errors = watchErrors(page)
  for (const c of CASES) {
    await test.step(`${c.kind} ${c.lang} ${c.forms ?? "一式"}`, async () => {
      await checkHtml(context, page, s, c)
      await checkPdf(page, s, c)
    })
  }
  expect(errors).toEqual([])
})
