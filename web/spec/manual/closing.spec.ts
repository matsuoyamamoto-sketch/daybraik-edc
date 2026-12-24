// 操作マニュアルの、試験の終わりの画像を撮る（../manual/README.md）。DM と LEAD_DM がキーオープンと試験の終了を行い（../manual/dm.md の 12・13 章）、
// できたアーカイブの延長を管理者が申請し、承認者が承認する（../manual/admin.md の 8 章）。試験は DEMO-103（試験全体のロックは済み）
import { expect, test } from "@playwright/test"
import { rails, readState, sessions, shooter, sign, type Person } from "./support"

type State = { dm: Person; lead: Person; admin: Person; approver: Person; closing: { oid: string; key_open: string; lifecycle: string }; archives: string }
const state = () => readState<State>()
const dmShot = shooter("dm")
const adminShot = shooter("admin")
const as = sessions()

test.describe.configure({ mode: "serial" })

test("DM の 12 章: キーオープン", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.dm)
  await page.goto(s.closing.key_open)
  await page.getByTestId("key-open-reason").fill("データベースを固定し、最終解析を始めるため")
  await dmShot(page, "35_key_open_request")
  await page.getByTestId("key-open-request").click()
  await sign(page, s.dm)
  await expect(page.getByText("キーオープンを申請しました。")).toBeVisible()

  const lead = await as(browser, s.lead)
  await lead.goto(s.closing.key_open)
  await lead.getByTestId("key-open-comment").fill("ロックと割付の数を確かめた")
  await dmShot(lead, "36_key_open_approve")
  await lead.getByTestId("key-open-approve").click()
  await sign(lead, s.lead, () => dmShot(lead, "37_sign_dialog"))
  await expect(lead.getByText("キーオープンを承認しました。")).toBeVisible()
})

test("DM の 13 章: 終了とアーカイブ", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.dm)
  await page.goto(s.closing.lifecycle)
  await expect(page.getByTestId("lifecycle-preconditions-ok")).toBeVisible()
  await page.getByTestId("lifecycle-reason").fill("最終解析のデータを固定したため")
  await dmShot(page, "38_lifecycle_request")
  await page.getByTestId("lifecycle-request").click()
  await page.getByTestId("lifecycle-request-submit").click()
  await expect(page.getByText("申請しました。承認できる人にメールで知らせました。")).toBeVisible()

  const lead = await as(browser, s.lead)
  await lead.goto(s.closing.lifecycle)
  await lead.getByTestId("lifecycle-approve").click()
  await sign(lead, s.lead)
  await expect(lead.getByText("試験を終了しました。アーカイブの作成を依頼しました。")).toBeVisible()
  rails(["edc:jobs:archives"])
  await expect(lead.getByTestId("lifecycle-archive-status")).toHaveText("検証済み", { timeout: 30_000 })

  await page.goto(s.closing.lifecycle)
  await expect(page.getByTestId("lifecycle-archive-status")).toHaveText("検証済み")
  await page.getByTestId("lifecycle-kind-finalize").click()
  await page.getByTestId("lifecycle-reason").fill("アーカイブの中身を確かめたため")
  await dmShot(page, "39_lifecycle_finalize")
  await page.getByTestId("lifecycle-request").click()
  await page.getByTestId("lifecycle-request-submit").click()
  await expect(page.getByText("申請しました。承認できる人にメールで知らせました。")).toBeVisible()
  await lead.goto(s.closing.lifecycle)
  await lead.getByTestId("lifecycle-approve").click()
  await sign(lead, s.lead)
  await expect(lead.getByText("アーカイブを確定しました。")).toBeVisible()
  await expect(lead.getByTestId("lifecycle-state")).toHaveText("アーカイブ済み")
})

test("管理者の 8 章: アーカイブの延長", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.admin)
  await page.goto(s.archives)
  await expect(page.getByText(s.closing.oid).first()).toBeVisible()
  await adminShot(page, "10_archives")
  await page.locator('[data-testid^="archive-link-"]').first().click()
  await expect(page.getByTestId("archive-reason")).toBeVisible()
  const field = page.getByTestId("archive-retain-until")
  await field.fill(`${new Date().getFullYear() + 20}-12-31`)
  await field.press("Tab")
  await page.getByTestId("archive-reason").fill("社内の規程の保存期間に合わせるため")
  await adminShot(page, "11_archive_extend")
  await page.getByTestId("archive-request").click()
  await page.getByTestId("archive-request-submit").click()
  await expect(page.getByTestId("archive-request")).toHaveCount(0)
  const path = new URL(page.url()).pathname

  const approver = await as(browser, s.approver)
  await approver.goto(path)
  await expect(approver.getByTestId("archive-approve")).toBeVisible()
  await adminShot(approver, "12_archive_approve")
  await approver.getByTestId("archive-approve").click()
  await sign(approver, s.approver)
  await expect(approver.getByTestId("archive-approve")).toHaveCount(0)
})
