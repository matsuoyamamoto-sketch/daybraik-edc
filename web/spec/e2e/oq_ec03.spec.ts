// OQ-EC-03（DS-14 4.4。段階 20 の 20-3。2026-12-19 のユーザーの決定）: 画面でチェックの有効・無効を切り替えると、監査証跡に残り、
// 切り替えた後の判定が変わることを、別の試験 E2C（準備 edc:e2e:prepare）で確かめる。
//   1. CRC が症例 A のバイタルサインに収縮期血圧 230 を入れると、EC.VS.001（80〜200 の外）の警告が出て、入力完了でクエリになる
//   2. DM が画面編集（DS-03 11.1）で EC.VS.001 を無効にして改訂 r2 を作り、UAT に展開する。展開の後の全例バッチ（DS-06 7 章。
//      テストのサーバはジョブを動かさないため edc:e2e:checks で流す）で、症例 A のクエリが「チェックが無効になったため」自動で閉じる
//   3. CRC が症例 B に同じ 230 を入れても、警告もクエリも出ない
//   4. DM が画面編集で有効に戻して r3 を UAT に展開すると、全例バッチで症例 A・B の両方にクエリが出る
//   5. DM が監査証跡の画面で、改訂の作成（変更理由と画面編集の要素）・UAT 展開・システムの自動のクローズを見る
import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type Ec03 = {
  oid: string
  version_path: string
  study_path: string
  queries_path: string
  audit_path: string
  vs: { subject: string; path: string }[]
  dm_cookie: Cookie
  crc_cookie: Cookie
  dm: { login: string }
}

const state = (): Ec03 => (JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as { oq_ec03: Ec03 }).oq_ec03

function runChecks(oid: string): string {
  return execFileSync("bin/rails", [`edc:e2e:checks[${oid}]`], {
    env: { ...process.env, RAILS_ENV: "test", EDC_DB_NAME: "edc_e2e", RAILS_LOG_LEVEL: "warn" },
    encoding: "utf8",
    timeout: 120_000,
  })
}

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

const MESSAGE = "収縮期血圧が想定範囲（80-200 mmHg）外です。ご確認ください。"

// バイタルサインに収縮期血圧 230・拡張期血圧 80 を入れて一時保存する。warned: EC.VS.001 の警告が出るか
async function enterVs(page: Page, path: string, today: string, warned: boolean) {
  await page.goto(path)
  await page.getByTestId("VS_MAIN.1.VSDAT").fill(today)
  await page.getByTestId("VS_MAIN.1.VSDAT").press("Tab")
  await page.getByTestId("VS_MAIN.1.SYSBP").fill("230")
  await page.getByTestId("VS_MAIN.1.DIABP").fill("80")
  await page.getByTestId("form-save").click()
  await expect(page.getByText("フォームを保存しました。")).toBeVisible()
  if (warned) await expect(page.getByTestId("VS_MAIN.1.SYSBP-check")).toContainText(MESSAGE)
  else await expect(page.getByTestId("VS_MAIN.1.SYSBP-check")).toHaveCount(0)
  // 入力完了（チェックに合わない値があれば、クエリになることの確かめの窓）
  await page.getByTestId("form-complete").click()
  const confirm = page.getByTestId("form-complete-confirm")
  if (warned) {
    await expect(page.getByText("チェックに合わない値が 1 件あります。")).toBeVisible()
    await confirm.click()
  } else await expect(confirm).toHaveCount(0)
  await expect(page.getByTestId("form-complete")).toHaveCount(0)
}

// 画面編集で EC.VS.001 の有効・無効を切り替えて適用し、次の改訂を UAT に展開する。展開の後の全例バッチも流す
async function toggleAndDeploy(page: Page, s: Ec03, from: string, to: string, active: boolean, reason: string) {
  const base = s.version_path.replace(/r1$/, from)
  await page.goto(base)
  await page.getByTestId("viewer-tab-checks").click()
  await page.getByTestId("edit-check:EC.VS.001").click()
  if (active) await page.getByTestId("edit-active").check()
  else await page.getByTestId("edit-active").uncheck()
  await page.getByTestId("edit-put").click()
  await expect(page.getByTestId("edit-bar")).toContainText("編集中の直しが 1 件")
  await page.getByTestId("edit-check").click()
  const confirm = page.getByTestId("edit-confirm")
  await expect(confirm).toContainText(`${from} → ${to}`)
  await expect(confirm.getByTestId("spec-change-check:EC.VS.001")).toBeVisible()
  await page.getByTestId("edit-confirm-reason").fill(reason)
  await page.getByTestId("edit-confirm-apply").click()
  await expect(page.getByText(`画面編集を適用して、改訂 ${to} を作りました。`)).toBeVisible()

  await page.goto(s.version_path.replace(/r1$/, to))
  // 改訂のチェックの一覧で、無効のチェックには「無効」の印
  await page.getByTestId("viewer-tab-checks").click()
  const row = page.getByTestId("spec-check-EC.VS.001")
  if (active) await expect(row).not.toContainText("無効")
  else await expect(row).toContainText("無効")
  await page.getByTestId("viewer-tab-info").click() // UAT 展開は版の情報のタブ
  await page.getByLabel("リリースの説明（5〜1000 文字）").fill(`EC.VS.001 を${active ? "有効" : "無効"}にした改訂の UAT 展開（OQ-EC-03）`)
  await page.getByTestId("deploy-submit").click()
  await expect(page.getByText(/UAT 版 .+ を作り、UAT のフォームを付け替えました。/)).toBeVisible()
  expect(runChecks(s.oid)).toMatch(/全例バッチ \d+ を流しました/)
}

// クエリ一覧（すべての状態）で、その症例の EC.VS.001 のクエリの行
async function checkQueries(page: Page, s: Ec03, subject: string) {
  await page.goto(`${s.queries_path}?status=all&subject=${subject}`)
  await expect(page.getByRole("heading", { name: "クエリ" })).toBeVisible()
  return page.getByTestId("queries").getByRole("row").filter({ hasText: MESSAGE })
}

test.use({ actionTimeout: 30_000 })

test("OQ-EC-03: 画面でチェックを無効・有効に切り替えて UAT に展開すると、監査証跡に残り、判定とクエリが変わる（URS-EC-006）", async ({
  page,
  context,
  baseURL,
}) => {
  test.setTimeout(300_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  const today = new Date().toLocaleDateString("sv-SE", { timeZone: "Asia/Tokyo" })
  const [a, b] = s.vs
  const offReason = "収縮期血圧のソフトレンジのチェックを止める（OQ-EC-03）"
  const onReason = "収縮期血圧のソフトレンジのチェックを戻す（OQ-EC-03）"

  // 1. 有効のとき: 症例 A の 230 は警告になり、入力完了でクエリになる
  await signIn(context, baseURL!, s.crc_cookie)
  await enterVs(page, a.path, today, true)
  await expect(page.getByTestId("VS_MAIN.1.SYSBP-queries")).toHaveText("1")

  // 2. DM が無効にして r2 を UAT に展開 → 全例バッチで症例 A のクエリが自動で閉じる
  await signIn(context, baseURL!, s.dm_cookie)
  await toggleAndDeploy(page, s, "r1", "r2", false, offReason)
  let rowA = await checkQueries(page, s, a.subject)
  await expect(rowA).toHaveCount(1)
  await expect(rowA).toContainText("閉じた")
  await expect(rowA).toContainText("システム")
  await rowA.click()
  await expect(page.getByRole("dialog").getByText("チェックが無効になったため、自動で閉じました。")).toBeVisible()

  // 3. 無効のとき: 症例 B の 230 は警告にもクエリにもならない
  await signIn(context, baseURL!, s.crc_cookie)
  await enterVs(page, b.path, today, false)
  await signIn(context, baseURL!, s.dm_cookie)
  await expect(await checkQueries(page, s, b.subject)).toHaveCount(0)

  // 4. DM が有効に戻して r3 を UAT に展開 → 全例バッチで症例 A・B の両方にクエリが出る
  await toggleAndDeploy(page, s, "r2", "r3", true, onReason)
  rowA = await checkQueries(page, s, a.subject)
  await expect(rowA.filter({ hasText: "未回答" })).toHaveCount(1)
  await expect(rowA.filter({ hasText: "閉じた" })).toHaveCount(1) // 無効にしたときに閉じたものは閉じたまま
  const rowB = await checkQueries(page, s, b.subject)
  await expect(rowB).toHaveCount(1)
  await expect(rowB).toContainText("未回答")

  // 5. 監査証跡: 改訂の作成（変更理由と画面編集の要素）・UAT 展開・システムの自動のクローズ
  await page.goto(s.audit_path)
  await expect(page.getByRole("heading", { name: "監査証跡" })).toBeVisible()
  const rows = page.getByTestId("audit-rows").locator("tbody tr")
  const panel = page.getByTestId("audit-detail")
  for (const [rev, reason] of [
    ["r2", offReason],
    ["r3", onReason],
  ]) {
    const created = rows.filter({ hasText: "spec_version.create" }).filter({ hasText: `${s.oid}/${rev}` })
    await expect(created).toHaveCount(1)
    await expect(created).toContainText(s.dm.login)
    await expect(created).toContainText("画面・人の操作")
    await created.click()
    await expect(panel).toContainText(reason)
    await expect(panel.getByTestId("audit-new-value")).toContainText("check:EC.VS.001")
    await page.keyboard.press("Escape")
  }
  await expect(rows.filter({ hasText: "release.deploy_uat" }).filter({ hasText: "（OQ-EC-03）" })).toHaveCount(2) // r2・r3（理由はリリースの説明）
  const closed = rows.filter({ hasText: "query.close" }).filter({ hasText: "システム・システム" })
  await expect(closed).toHaveCount(1)
  await expect(closed).toContainText("チェックが無効になったため、自動で閉じました。")

  expect(errors).toEqual([])
})
