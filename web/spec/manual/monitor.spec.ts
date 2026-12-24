// 操作マニュアル「モニター」（../manual/monitor.md）の画像を、手順のとおりに操作しながら撮る（../manual/README.md）
import { expect, test } from "@playwright/test"
import { readState, sessions, shooter, type Person } from "./support"

type State = { monitor: Person; daily: Record<string, string> }
const state = () => readState<State>()
const shot = shooter("monitor")
const as = sessions()

test.describe.configure({ mode: "serial" })

test("1 章: ホームと症例の一覧", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.monitor)
  await expect(page.getByText(s.daily.oid).first()).toBeVisible()
  await shot(page, "01_home")
  await page.goto(s.daily.subjects)
  await expect(page.getByText(s.daily.first)).toBeVisible()
  await shot(page, "02_subjects")
})

test("2 章: SDV", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.monitor)
  await page.setViewportSize({ width: 1440, height: 800 })
  await page.goto(s.daily.sdv)
  await expect(page.getByTestId("sdv-table")).toBeVisible()
  await shot(page, "03_sdv_list")

  const row = () => page.getByTestId(`sdv-row-${s.daily.first}`).filter({ hasText: "適格性" })
  await row().getByRole("link").first().click()
  await expect(page.getByTestId("sdv-back-to-list")).toBeVisible()
  await expect(page.getByTestId("sdv-record-selected")).toBeDisabled()
  await page.getByTestId("IE_MAIN.1.IEYN-sdv-check").check()
  await expect(page.getByTestId("sdv-record-selected")).toBeEnabled()
  await shot(page, "04_sdv_form")
  await page.getByTestId("sdv-record-selected").click()
  await expect(page.getByText("1 項目を SDV 済みにしました。")).toBeVisible()
  await expect(row()).toHaveCount(0)

  await page.getByTestId("sdv-status").getByText("SDV 後に修正").click()
  await expect(page.getByTestId("sdv-modified-item")).toBeVisible()
  await shot(page, "05_sdv_modified")
})

test("3 章: クエリ", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.monitor)
  await page.setViewportSize({ width: 1440, height: 860 })
  await page.goto(s.daily.first_vs)
  await page.getByTestId("VS_MAIN.1.PULSE-queries").click()
  const panel = page.getByRole("dialog")
  await panel.getByTestId("query-new-text").fill("脈拍数を直した理由を、原資料でご確認ください。")
  await shot(page, "06_query_raise")
  await panel.getByTestId("query-raise").click()
  await expect(page.getByText(/クエリ Q-\d+ を出しました/)).toBeVisible()

  await page.goto(s.daily.queries)
  await expect(page.getByTestId("queries")).toBeVisible()
  await shot(page, "07_queries_open")
  await page.goto(`${s.daily.queries}?status=answered`)
  await page.getByTestId("queries").getByRole("row").filter({ hasText: "発疹の部位" }).click()
  await expect(panel.getByText("原資料を確認しました。部位は前腕です。")).toBeVisible()
  await panel.getByText("確認して閉じる").first().click()
  await panel.getByRole("textbox").fill("原資料と一致していることを確かめました。")
  await shot(page, "08_query_answered")
  await panel.getByRole("button", { name: "確認して閉じる" }).click()
  await expect(page.getByText(/クエリ Q-\d+ を閉じました。/)).toBeVisible()
  await page.setViewportSize({ width: 1280, height: 800 })
})

test("4 章・5 章: KRI と出力", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.monitor)
  await page.goto(s.daily.kri)
  await expect(page.getByTestId("kri-table")).toBeVisible()
  await shot(page, "09_kri")
  await page.goto(s.daily.exports)
  await expect(page.getByTestId("export-kind")).toBeVisible()
  await shot(page, "10_exports")
})
