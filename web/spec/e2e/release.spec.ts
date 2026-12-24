// 公開の申請の通しのテスト（DS-11。ユーザーの決定 2026-12-11。URS-REL-002・004・006）: DM がリリースの画面で前提条件（すべて ✓）と
// 変更の数を確かめ、説明を書いて「申請して送付」する。送付したパッケージの欄は本番の結果を待つ（本番の結果の知らせを UAT が記録する。
// 2026-12-13）。届かないときの欄を開き、本番の承認画面のパッケージ ID と版の番号を打ち込み、本番で確かめた印を付けて結果を記録すると、
// UAT 側の公開版になり、版の履歴に並ぶ。本番の取り込み・承認（電子署名）と結果の知らせは RSpec と本番環境（edc:dev:prodsim）で試す
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = { dm_cookie: Cookie; release_path: string }

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

test("DM が公開を申請して送付し、本番の結果を待つ。届かないときは手で記録する（URS-REL-002・004・006）", async ({ page, context, baseURL }) => {
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  await signIn(context, baseURL!, s.dm_cookie)

  await page.goto(s.release_path)
  await expect(page.getByRole("heading", { level: 2, name: /のリリース$/ })).toBeVisible()
  await expect(page.locator("nav").getByText("リリース")).toBeVisible()
  const pre = page.getByTestId("release-preconditions")
  await expect(pre.locator("tr")).toHaveCount(7)
  await expect(pre).toContainText("公開版からの変更") // 最初の公開は対象外（✓）
  await expect(pre.locator("tr[data-ok='0']")).toHaveCount(0)
  await expect(page.getByTestId("release-expected")).toContainText("v1.0")
  await expect(pre).toContainText("実施中") // 試験の状態は言葉で（active ではなく）
  await expect(page.getByText(/^追加 \d+$/)).toBeVisible() // 公開前は移行の分類でなく操作で数える

  // 説明が短いとサーバが断る（5 文字以上）。ブラウザの minLength を外して送る
  await page.getByTestId("release-note").evaluate((el) => el.removeAttribute("minlength"))
  await page.getByTestId("release-note").fill("短い")
  await page.getByTestId("release-submit").click()
  await expect(page.getByText(/5.*1000/)).toBeVisible()
  await expect(page.getByTestId("release-package")).toHaveCount(0)

  await page.getByTestId("release-note").fill("最初の公開（通しのテスト）")
  await page.getByTestId("release-submit").click()
  const pkg = page.getByTestId("release-package")
  await expect(pkg).toBeVisible()
  const no = (await page.getByTestId("release-package-no").textContent())!.trim()
  expect(no).toMatch(/^pkg_[0-9A-Z]{26}$/)
  await expect(page.getByText(`パッケージ ${no}（v1.0）を作り、本番の受け取り箱に送りました`)).toBeVisible()
  await expect(pkg).toContainText(`incoming/`)
  await expect(page.getByTestId("release-submit")).toHaveCount(0) // 一度に 1 件
  await expect(page.getByText(`自動で記録されます`).first()).toBeVisible()

  // 本番の結果を待つ（画面が 15 秒ごとに読み直し、届けば記録される。押すボタンはない）
  await expect(page.getByTestId("release-waiting")).toContainText("15 秒ごと")
  await expect(page.getByTestId("release-check-result")).toHaveCount(0)
  await expect(page.getByTestId("release-record")).toBeHidden() // 手で記録する欄はたたんである

  // 届かないときの記録: 本番の申請の画面で確かめた印を付けるまで押せない（2026-12-13 のユーザーの選択）。パッケージ ID が違えば
  // 記録しない。合えば UAT 側の公開版 v1.0
  await page.getByTestId("release-fallback").click()
  await page.getByTestId("release-confirm-package").fill("pkg_00000000000000000000000000")
  await page.getByTestId("release-label").fill("v1.0")
  await expect(page.getByTestId("release-record")).toBeDisabled()
  await page.getByTestId("release-record-confirmed").check()
  await page.getByTestId("release-record").click()
  await expect(page.getByText("確かめのパッケージ ID が違います")).toBeVisible()
  await page.getByTestId("release-confirm-package").fill(no)
  // 版の番号は番号だけを出す（「v1.0（u1）」を写して入れると記録しない）
  await expect(page.getByTestId("release-package-label")).toHaveText("v1.0")
  await page.getByTestId("release-label").fill("v1.0（u1）")
  await page.getByTestId("release-record").click()
  await expect(page.getByText("「v1.0（u1）」が、このパッケージの番号と違います")).toBeVisible()
  await page.getByTestId("release-label").fill("v1.0")
  await page.getByTestId("release-record").click()
  await expect(page.getByText("UAT 側の公開版 v1.0 を記録しました。")).toBeVisible()
  await expect(page.getByTestId("release-published")).toHaveText("v1.0")
  await expect(page.getByTestId("release-past")).toContainText(no)
  await expect(page.getByTestId(`release-past-source-${no}`)).toContainText("手で記録")
  await expect(page.getByTestId("release-history")).toContainText("v1.0")
  await expect(page.getByTestId("release-submit")).toBeVisible() // 次のパッケージを作れる
  expect(errors).toEqual([])
})
