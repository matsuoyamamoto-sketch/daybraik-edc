// 操作マニュアル「管理者」（../manual/admin.md）の画像を、手順のとおりに操作しながら撮る（../manual/README.md）。
// アーカイブの章の画像は、試験の終了に続けて closing.spec.ts が撮る
import { expect, test } from "@playwright/test"
import { readState, sessions, shooter, type Person } from "./support"

type State = {
  dm: Person
  lead: Person
  admin: Person
  users: string
  locked_user: string
  monitor_user: string
  institutions: string
  global_audit: string
  daily: Record<string, string>
}
const state = () => readState<State>()
const shot = shooter("admin")
const as = sessions()

test.describe.configure({ mode: "serial" })

test("1 章・2 章: ユーザー管理と管理者権限", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.admin)
  await page.goto(s.users)
  await expect(page.getByTestId("users")).toBeVisible()
  await shot(page, "01_users")
  await page.getByLabel("メールアドレス").fill("newadmin@example.org")
  await page.getByRole("textbox", { name: "氏名", exact: true }).fill("見本 翼（利用者の管理者）")
  await page.getByRole("button", { name: "招待する" }).scrollIntoViewIfNeeded()
  await shot(page, "02_invite")
  await page.goto(s.monitor_user)
  const grant = page.getByTestId("global-role-grant")
  await grant.getByLabel(/^AUDIT_GLOBAL/).check()
  await grant.getByRole("textbox", { name: "理由" }).fill("社内の点検の担当")
  await page.getByTestId("global-roles").scrollIntoViewIfNeeded()
  await shot(page, "03_global_roles")
  await grant.getByRole("button", { name: "付ける" }).click()
  await expect(page.getByText("管理者権限を付けました。")).toBeVisible()
})

test("3 章: 困っている人への対応", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.admin)
  await page.goto(s.locked_user)
  await shot(page, "04_locked_user")
  const unlock = page.getByRole("button", { name: "ロックを解除する" })
  await unlock.scrollIntoViewIfNeeded()
  await shot(page, "05_user_operations")
})

test("4 章: 試験の作成", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.admin)
  await page.goto("/")
  await page.getByRole("link", { name: "新しい試験" }).click()
  await page.getByLabel("試験 OID").fill("DEMO-104")
  await page.getByLabel("試験名（日本語）").fill("架空薬 XY-456 の第 II 相試験（操作マニュアルの見本）")
  await page.getByLabel("DM のログイン ID").fill(s.dm.login)
  await page.getByLabel("LEAD_DM（データマネジメント責任者）のログイン ID").fill(s.lead.login)
  await page.getByLabel("理由（任意）").fill("新しい試験の開始")
  await page.evaluate(() => window.scrollTo(0, 0))
  await shot(page, "06_study_new")
  await page.getByRole("button", { name: "試験を作る" }).click()
  await expect(page.getByText("試験 DEMO-104 を作りました。")).toBeVisible()
})

test("5 章: 医療機関の辞書", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.admin)
  await page.goto(s.institutions)
  await expect(page.getByRole("heading", { name: "医療機関の辞書", level: 2 })).toBeVisible()
  await shot(page, "07_institutions")
  await page.locator('input[type="file"]').setInputFiles(s.daily.new_institutions)
  await page.getByRole("button", { name: "取り込む" }).click()
  await expect(page.getByTestId("diff-added")).toBeVisible()
  await page.getByTestId("staged").evaluate((el) => window.scrollTo(0, el.getBoundingClientRect().top + window.scrollY - 80))
  await shot(page, "08_institutions_diff")
  await page.getByTestId("staged").getByRole("button", { name: "この辞書に入れ替える" }).click()
  const dialog = page.getByRole("dialog")
  await dialog.getByRole("button", { name: "この辞書に入れ替える" }).click()
  await expect(page.getByText("医療機関の辞書を入れ替えました（3 件）。")).toBeVisible()
})

test("7 章: 全体の監査証跡", async ({ browser }) => {
  const s = state()
  const page = await as(browser, s.admin)
  await page.goto(s.global_audit)
  await expect(page.getByTestId("audit-rows")).toBeVisible()
  await shot(page, "09_global_audit")
})
