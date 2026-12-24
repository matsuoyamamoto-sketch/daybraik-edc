// OQ-SYS-03（DS-14 4.4。段階 20 の 20-6。2026-12-19 のユーザーの決定）: 日時を UTC で保存し、利用者のタイムゾーンで表示する（タイムゾーンの
// 違う 2 人で同じ記録を見る）。画面を日本語と英語で切り替える（URS-I18N-001・002）。別の試験 E2T（準備 edc:e2e:prepare）で:
//   1. LEAD_DM がアカウントの画面の「表示の設定」で、タイムゾーンを検索できる一覧から America/New_York に変える
//   2. DM（Asia/Tokyo のまま）と LEAD_DM が、監査証跡の同じ行（理由を付けて施設を追加した記録）を開く。日時（UTC）は同じで、日時は
//      それぞれのタイムゾーンの現地の時刻（Asia/Tokyo は UTC+9、America/New_York は UTC−5。夏時間は −4）とタイムゾーンの略号
//   3. LEAD_DM が言語を English に変えると、アカウントの画面と監査証跡の画面が英語になり、同じ行の日時は New York の時刻のまま
// 表示の設定の変更が監査証跡（全体の user.update）に残ることと、DB のセッションのタイムゾーンが UTC であることは RSpec
// （spec/requests/user_profile_spec.rb）で確かめる
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext, type Locator, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type Sys03 = { study: string; audit_path: string; reason: string; dm_cookie: Cookie; lead_cookie: Cookie }

const state = (): Sys03 => (JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as { oq_sys03: Sys03 }).oq_sys03

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

// 「YYYY-MM-DD HH:MM:SS」の、そのタイムゾーンの現地の日時（sv-SE はこの形で出る。夏時間も Intl が扱う）
function local(utc: string, timeZone: string): string {
  return new Intl.DateTimeFormat("sv-SE", {
    timeZone, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit", hour12: false,
  }).format(new Date(utc))
}

// 右のパネルの項目の値（項目と値の縦の表）
const detail = (panel: Locator, label: string) =>
  panel.locator("tr").filter({ has: panel.page().locator("th").getByText(label, { exact: true }) }).locator("td")

// 監査証跡の画面で、理由を付けて施設を追加した行（新しい順の最初）を開き、番号・日時・日時（UTC）を返す
async function openRow(page: Page, s: Sys03, labels: { seq: string; at: string; atUtc: string }) {
  await page.goto(s.audit_path)
  const row = page.getByTestId("audit-rows").locator("tbody tr").filter({ hasText: s.reason }).first()
  await row.click()
  const panel = page.getByTestId("audit-detail")
  await expect(panel).toContainText(labels.atUtc) // Drawer の根の要素は大きさがなく、toBeVisible では確かめられない
  const seq = (await detail(panel, labels.seq).textContent())!.trim()
  const at = (await detail(panel, labels.at).textContent())!.trim()
  const atUtc = (await detail(panel, labels.atUtc).textContent())!.trim()
  expect(atUtc).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/)
  await expect(panel).toContainText(s.reason)
  await page.keyboard.press("Escape")
  return { seq, at, atUtc }
}

const JA = { seq: "番号", at: "日時", atUtc: "日時（UTC）" }
const EN = { seq: "Number", at: "Date and time", atUtc: "Date and time (UTC)" }

test.use({ actionTimeout: 30_000 })

test("OQ-SYS-03: タイムゾーンの違う 2 人が監査証跡の同じ行を見ると、UTC は同じで現地の日時がそれぞれのタイムゾーンになる。画面は日本語と英語を切り替えられる（URS-I18N-001・002）", async ({ page, context, baseURL }) => {
  test.setTimeout(120_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))

  // 1. LEAD_DM: アカウントの画面の表示の設定で、タイムゾーンを America/New_York に（検索できる一覧）
  await signIn(context, baseURL!, s.lead_cookie)
  await page.goto("/account")
  await expect(page.getByRole("row", { name: /^言語/ })).toContainText("日本語")
  await expect(page.getByRole("row", { name: /^タイムゾーン/ })).toContainText("Asia/Tokyo（UTC+09:00）")
  const form = page.getByTestId("account-display-form")
  const save = form.getByRole("button", { name: "保存する" })
  await expect(save).toBeDisabled()
  const tz = form.getByRole("combobox", { name: "タイムゾーン", exact: true })
  await tz.click()
  await tz.fill("new_york")
  await expect(page.getByRole("option", { name: /^Asia\/Tokyo/ })).toHaveCount(0)
  await page.getByRole("option", { name: /^America\/New_York（UTC-0[45]:00）$/ }).click()
  await save.click()
  await expect(page.getByText("表示の設定を変えました。")).toBeVisible()
  await expect(page.getByRole("row", { name: /^タイムゾーン/ })).toContainText(/America\/New_York（UTC-0[45]:00）/)

  // 2. DM（Asia/Tokyo）と LEAD_DM（America/New_York）が監査証跡の同じ行を見る
  await signIn(context, baseURL!, s.dm_cookie)
  const tokyo = await openRow(page, s, JA)
  expect(tokyo.at).toBe(`${local(tokyo.atUtc, "Asia/Tokyo")}（JST）`)

  await signIn(context, baseURL!, s.lead_cookie)
  const newYork = await openRow(page, s, JA)
  expect(newYork.seq).toBe(tokyo.seq) // 同じ記録
  expect(newYork.atUtc).toBe(tokyo.atUtc) // 保存は UTC の 1 つ
  expect(newYork.at).toMatch(/（E[SD]T）$/)
  expect(newYork.at).toBe(`${local(newYork.atUtc, "America/New_York")}（${newYork.at.slice(-4, -1)}）`)
  expect(newYork.at).not.toBe(tokyo.at)

  // 3. LEAD_DM が言語を English に変えると、画面が英語になる（日時は New York のまま）
  await page.goto("/account")
  await form.getByRole("combobox", { name: "言語", exact: true }).click()
  await page.getByRole("option", { name: "English", exact: true }).click()
  await form.getByRole("button", { name: "保存する" }).click()
  await expect(page.getByText("Your display settings were changed.")).toBeVisible()
  await expect(page.getByRole("heading", { name: "Account", exact: true })).toBeVisible()
  await expect(page.getByRole("row", { name: /^Language/ })).toContainText("English")
  await expect(page.getByRole("row", { name: /^Time zone/ })).toContainText(/America\/New_York \(UTC-0[45]:00\)/)
  const english = await openRow(page, s, EN)
  await expect(page.getByRole("heading", { name: "Audit trail", exact: true })).toBeVisible()
  expect(english.seq).toBe(tokyo.seq)
  expect(english.atUtc).toBe(tokyo.atUtc)
  expect(english.at).toBe(`${local(english.atUtc, "America/New_York")} ${newYork.at.slice(-4, -1)}`)

  // 日本語に戻す（英語の画面の表示の設定から）
  await page.goto("/account")
  await form.getByRole("combobox", { name: "Language", exact: true }).click()
  await page.getByRole("option", { name: "日本語", exact: true }).click()
  await form.getByRole("button", { name: "Save" }).click()
  await expect(page.getByText("表示の設定を変えました。")).toBeVisible()
  await expect(page.getByRole("heading", { name: "アカウント", exact: true })).toBeVisible()

  expect(errors).toEqual([])
})
