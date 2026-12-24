// 操作マニュアル「割付責任者」（../manual/randomization.md）の画像を、手順のとおりに操作しながら撮る（../manual/README.md）。
// 試験は DEMO-105（最小化法。割付 8 例）と DEMO-106（割付表方式）
import { expect, test } from "@playwright/test"
import { rails, readState, sessions, shooter, type Person } from "./support"

type State = {
  rand: Person
  randomization: Record<"oid" | "allocations" | "verifications" | "simulations" | "exports" | "subject" | "list_oid" | "lists" | "new_list", string>
}
const state = () => readState<State>()
const shot = shooter("randomization")
const as = sessions()

test.describe.configure({ mode: "serial" })

test("1 章・2 章: ホームと割付の一覧", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.rand)
  await shot(page, "01_home")
  await page.goto(s.randomization.allocations)
  await expect(page.getByTestId("unblinded-banner")).toBeVisible()
  await expect(page.getByTestId("allocations").locator("tbody tr")).toHaveCount(8)
  await page.setViewportSize({ width: 1280, height: 1100 })
  await shot(page, "02_allocations")
  await page.setViewportSize({ width: 1280, height: 800 })
  // 緊急キーオープンの知らせのリンク先（症例の画面）は、標準のロールでは開けない（本文に書いた注意）
  expect((await page.request.get(s.randomization.subject)).status()).toBe(403)
})

test("3 章: 割付表（割付表方式の試験）", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.rand)
  await page.goto(s.randomization.lists)
  await expect(page.getByTestId("remaining")).toBeVisible()
  await shot(page, "03_lists")
  await page.locator('input[type="file"]').setInputFiles(s.randomization.new_list)
  await page.getByTestId("list-reason").fill("登録の進みに合わせた割付表の追加")
  await page.getByTestId("list-preview-button").click()
  const register = page.getByTestId("list-register")
  await expect(register).toBeEnabled()
  await register.scrollIntoViewIfNeeded()
  await shot(page, "04_list_preview")
  await register.click()
  await expect(page.getByText(/割付表 \d+ を登録しました（8 行）。/)).toBeVisible()
})

test("4 章: リプレイ検証", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.rand)
  await page.goto(s.randomization.verifications)
  await page.getByTestId("verify-run").click()
  await expect(page.getByText("割付 8 件を再計算し、すべて一致しました。")).toBeVisible({ timeout: 60_000 })
  await shot(page, "05_verifications")
  await page.getByRole("link", { name: "報告を見る" }).first().click()
  await expect(page.getByTestId("verify-report")).toBeVisible()
})

test("5 章: シミュレーション", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.rand)
  await page.goto(s.randomization.simulations)
  await page.getByTestId("sim-subjects").fill("200")
  await page.getByTestId("sim-sites").fill("10")
  await page.getByTestId("sim-reps").fill("2000")
  await page.getByTestId("sim-seed").fill("20261224")
  await page.getByTestId("sim-percent-ECOG.ECOG101-0").fill("60")
  await page.getByTestId("sim-percent-ECOG.ECOG101-1").fill("40")
  await expect(page.getByTestId("sim-sum-ECOG.ECOG101")).toHaveText("合計 100%")
  await page.setViewportSize({ width: 1280, height: 1000 })
  await shot(page, "06_simulation_request")
  await page.setViewportSize({ width: 1280, height: 800 })
  await page.getByTestId("sim-submit").click()
  await expect(page.getByTestId("sim-polling")).toBeVisible()
  rails(["edc:manual:simulations"])
  await expect(page.getByTestId("simulations").getByText("完了")).toBeVisible({ timeout: 30_000 })
  const [report] = await Promise.all([page.context().waitForEvent("page"), page.getByRole("link", { name: "報告を開く" }).click()])
  await expect(report.getByRole("heading", { name: "4. 群間のバランス" })).toBeVisible()
  await report.setViewportSize({ width: 1100, height: 900 })
  await report.getByRole("heading", { name: "4. 群間のバランス" }).evaluate((el) => el.scrollIntoView())
  await shot(report, "07_simulation_report")
  await report.close()
})

test("6 章: 割付群の出力", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.rand)
  await page.goto(s.randomization.exports)
  await page.getByTestId("rand-export-submit").click()
  await expect(page.getByText(/出力を依頼しました（exp_/)).toBeVisible()
  rails(["edc:jobs:exports"])
  await expect(page.getByTestId("export-jobs").getByTestId("export-status").first()).toHaveText("完了")
  await page.evaluate(() => window.scrollTo(0, 0))
  await page.setViewportSize({ width: 1280, height: 900 })
  await shot(page, "08_export")
})
