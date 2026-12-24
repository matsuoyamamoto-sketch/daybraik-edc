// 割付の画面の通しのテスト（DS-09 12 章。URS-RND-001・002・004・005）: 責任医師が症例の詳細の割付の Visit のカードで前提を確かめて
// 割り付け（確認のダイアログだけ）、緊急キーオープンのダイアログで理由と再認証（ログイン ID とパスワード）を送って群を見る（閉じたら消える）。
// 割付責任者は非盲検の画面（ヘッダーの帯が濃いオレンジ・「非盲検」の表示）で割付の一覧を見る。サーバは本番と同じ非盲検の接続（edc_unblinded）
// 15-8: 割付責任者が非盲検の画面の「出力」タブで割付群を依頼し、定期処理のワーカー（本番と同じ非盲検の接続）が作った zip をダウンロードする。
// 盲検の出力の画面の一覧には出ない（DS-12 7.5・決定 9。URS-EXP-006）
import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext } from "@playwright/test"
import { downloadZip, zipEntry } from "./zip"

type Cookie = { name: string; value: string }
type State = {
  pi_cookie: Cookie
  rand_cookie: Cookie
  pi: { login: string; password: string }
  ready_subject: string
  ready_subject_path: string
  rand_allocations_path: string
  exports_path: string
  study: string
}

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

test("責任医師が割り付け、緊急キーオープンで群を見る。割付責任者は非盲検の画面で割付を見る（URS-RND-001・002・004・005）", async ({
  page,
  context,
  baseURL,
}) => {
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))

  // 責任医師: 前提がそろっている → 割り付ける → 確認のダイアログ → 割付番号が出る（群は出ない）
  await signIn(context, baseURL!, s.pi_cookie)
  await page.goto(s.ready_subject_path)
  const panel = page.getByTestId("randomization")
  // 前提条件と因子の表はたたんで、数だけ出す（2026-12-13）。開くと一覧と表が見える
  await expect(panel.getByTestId("randomization-checks-all-ok")).toBeVisible()
  await expect(panel.getByTestId("randomization-checks")).toBeHidden()
  await panel.getByTestId("randomization-checks-toggle").click()
  await expect(panel.getByTestId("randomization-checks")).toBeVisible()
  await expect(panel.getByTestId("randomization-factor-values")).toBeVisible()
  await panel.getByTestId("randomize-open").click()
  await expect(page.getByTestId("randomize-confirm-factors")).toBeVisible()
  await page.getByTestId("randomize-submit").click()
  await expect(page.getByText(new RegExp(`${s.ready_subject}.*割り付けました`))).toBeVisible()
  await expect(panel.getByTestId("randomize-open")).toHaveCount(0)
  await expect(page.locator("body")).not.toContainText(/XY-123|プラセボ/)
  // 割り付けたら割付の内容を自動でたたみ（前提条件を開いたまま割り付けても）、「割り付ける」の所に「割付済み」を出す（2026-12-15）
  await expect(panel.getByTestId("randomization-done")).toHaveText("割付済み")
  await expect(panel.getByTestId("randomization-details-toggle")).toHaveAttribute("aria-expanded", "false")
  await expect(panel.getByTestId("randomization-details")).toBeHidden()
  await panel.screenshot({ path: "tmp/e2e/randomization_done.png" })
  await panel.getByTestId("randomization-details-toggle").click()
  await expect(panel.getByTestId("randomization-factors")).toBeVisible()

  // 緊急キーオープン: 理由・ログイン ID・パスワード → 群はダイアログにだけ。閉じると消え、開示の記録が出る
  await panel.getByTestId("unblind-open").click()
  const dialog = page.getByTestId("unblind-dialog")
  await dialog.getByTestId("unblind-reason").fill("重篤な有害事象の治療方針を決めるため（通しのテスト）")
  await dialog.getByTestId("unblind-login").fill(s.pi.login)
  await dialog.getByTestId("unblind-password").fill(s.pi.password)
  await dialog.getByTestId("unblind-submit").click()
  await expect(dialog.getByTestId("unblind-result")).toContainText(/XY-123|プラセボ/)
  await dialog.getByTestId("unblind-close").click()
  await expect(page.getByTestId("unblindings")).toBeVisible()
  await expect(page.locator("body")).not.toContainText(/XY-123|プラセボ/)

  // 割付責任者: 非盲検の帯と割付の一覧（群）
  await signIn(context, baseURL!, s.rand_cookie)
  await page.goto(s.rand_allocations_path)
  await expect(page.getByTestId("unblinded-banner")).toContainText("非盲検")
  const header = page.locator("header").first()
  await expect(header).toHaveCSS("background-color", "rgb(194, 65, 12)")
  const row = page.getByTestId("allocations").getByRole("row").filter({ hasText: s.ready_subject })
  await expect(row).toContainText(/XY-123|プラセボ/)
  await page.getByTestId("rand-tab-verifications").click()
  await expect(page.getByTestId("verify-run")).toBeVisible()
  await expect(page.getByTestId("unblinded-banner")).toBeVisible()
  expect(errors).toEqual([])
})

test("割付責任者が出力のタブで割付群を依頼し、ワーカーが非盲検の接続で作った zip をダウンロードする。盲検の出力の画面には出ない（URS-EXP-006）", async ({
  page,
  context,
  baseURL,
}) => {
  test.setTimeout(120_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  await signIn(context, baseURL!, s.rand_cookie)
  await page.goto(s.rand_allocations_path)
  await page.getByTestId("rand-tab-exports").click()
  await expect(page.getByTestId("unblinded-banner")).toBeVisible()
  await expect(page.getByTestId("rand-export-note")).toBeVisible()
  await page.getByTestId("rand-export-format-sas").click()
  await page.getByTestId("rand-export-submit").click()
  await expect(page.getByText(/出力を依頼しました（exp_/)).toBeVisible()
  const row = page.getByTestId("export-jobs").locator("tbody tr").first()
  await expect(row).toContainText("割付群（CSV・SAS）")

  // 定期処理（テストのサーバはジョブを動かさない）。本番と同じく非盲検の接続（edc_unblinded）で割付の行を読む
  execFileSync("bin/rails", ["edc:jobs:exports"], {
    env: { ...process.env, RAILS_ENV: "test", EDC_DB_NAME: "edc_e2e", RAILS_LOG_LEVEL: "warn" },
    stdio: ["ignore", "inherit", "inherit"],
    timeout: 90_000,
  })
  await expect(row.getByTestId("export-status")).toHaveText("完了", { timeout: 15_000 })
  const link = row.getByTestId("export-file")
  await expect(link).toHaveText(new RegExp(`^${s.study}_rand_assignments_\\d{8}T\\d{6}Z\\.zip$`))
  const zip = await downloadZip(row)
  expect(zip.password).not.toBeNull()
  expect(zipEntry(zip, "restore/ALLOCATIONS.jsonl").toString("utf8")).toContain("allocation_no")

  // 盲検の出力の画面の一覧には出ない
  await page.goto(s.exports_path)
  await expect(page.locator("body")).not.toContainText("割付群（CSV")
  expect(errors).toEqual([])
})
