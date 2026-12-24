// 管理者権限の画面と試験の付与の取り消しの通しのテスト（DS-01 5.6、DS-02 3.1。2026-12-14。URS-USR-007）: 利用者の管理者が、
// 利用者の詳細でチェックボックスで 2 つ（試験の作成とライブラリの登録・CRF ライブラリの管理）を選んで理由を入れていっぺんに付け、一覧の管理者権限の列に出て、
// 詳細で 1 つを理由を入れて外す。
// DM が試験の利用者の画面で、行に理由を入れて付与を取り消すと、一覧から消える
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = {
  admin_cookie: Cookie
  dm_cookie: Cookie
  global_target: string
  global_target_path: string
  members_path: string
  revokee: string
  pending_email: string
}

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

test("利用者の管理者が管理者権限をいっぺんに 2 つ理由を入れて付けて 1 つ外し、DM が試験の付与を理由を入れて取り消す（URS-USR-007）", async ({ page, context, baseURL }) => {
  const s = state()
  await signIn(context, baseURL!, s.admin_cookie)
  await page.goto(s.global_target_path)
  const card = page.getByTestId("global-roles")
  await expect(card).toContainText("管理者権限はありません。")

  // チェックボックスでいっぺんに 2 つ（2026-12-14 のユーザーの決定）
  const grant = page.getByTestId("global-role-grant")
  await expect(grant.getByRole("button", { name: "付ける" })).toBeDisabled()
  await grant.getByLabel("STUDY_ADMIN（試験の作成とライブラリの登録）").check()
  await grant.getByLabel("LIBRARY_MGR（CRF ライブラリの管理）").check()
  await grant.getByRole("textbox", { name: "理由" }).fill("試験の作成とライブラリの担当")
  await grant.getByRole("button", { name: "付ける" }).click()
  await expect(page.getByText("管理者権限を付けました。")).toBeVisible()
  await expect(page.getByTestId("global-role-held")).toHaveCount(2)
  await expect(card).toContainText("STUDY_ADMIN（試験の作成とライブラリの登録）")
  await expect(card).toContainText("LIBRARY_MGR（CRF ライブラリの管理）")

  // 一覧の管理者権限の列
  await page.goto(`/admin/users?q=${encodeURIComponent(s.global_target)}`)
  const listed = page.getByTestId("users").locator("tbody tr").filter({ hasText: s.global_target })
  await expect(listed).toContainText("STUDY_ADMIN")
  await expect(listed).toContainText("LIBRARY_MGR")

  // 1 つを外す
  await page.goto(s.global_target_path)
  const held = page.getByTestId("global-role-held").filter({ hasText: "STUDY_ADMIN" })
  await held.getByRole("textbox").fill("担当の終了")
  await held.getByRole("button", { name: "外す" }).click()
  await expect(page.getByText("管理者権限を外しました。")).toBeVisible()
  await expect(page.getByTestId("global-role-held")).toHaveCount(1)
  await expect(page.getByTestId("global-role-held")).toContainText("LIBRARY_MGR")

  // DM: 試験の利用者の行で付与を取り消す
  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto(s.members_path)
  const row = page.getByTestId("members").locator("tbody tr").filter({ hasText: s.revokee })
  await expect(row).toHaveCount(1)
  await row.getByRole("textbox", { name: "付与を取り消す理由" }).fill("異動")
  await row.getByRole("button", { name: "取り消す" }).click()
  await expect(page.getByText("付与を取り消しました。")).toBeVisible()
  await expect(page.getByTestId("members").locator("tbody tr").filter({ hasText: s.revokee })).toHaveCount(0)
})

test("DM が AI の一括で残った本人確認待ちを、氏名を直し本人確認の方法を選んで招待する（ホームに件数。DS-02 9.2・URS-USR-004）", async ({ page, context, baseURL }) => {
  const s = state()
  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto("/")
  await expect(page.getByText("本人確認待ち 1")).toBeVisible()
  await page.goto(s.members_path)
  const card = page.getByTestId("pending-invitations")
  const row = card.locator("tbody tr").filter({ hasText: s.pending_email })
  await expect(row).toHaveCount(1)
  await expect(row).toContainText("通しのテストの施設の担当者（AI の一括）")
  await row.getByRole("button", { name: "本人確認して招待" }).click()

  const dialog = page.getByRole("dialog")
  await expect(dialog.getByTestId("pending-invite-submit")).toBeDisabled()
  await dialog.getByRole("textbox", { name: "氏名", exact: true }).fill("架空 直した CRC")
  await dialog.getByTestId("pending-verification-method").click()
  await page.getByRole("option", { name: "職員名簿・人事情報" }).click()
  await dialog.getByTestId("pending-invite-submit").click()
  await expect(page.getByText(`${s.pending_email} を招待しました。本人に招待のメールを送りました。`)).toBeVisible()
  await expect(page.getByTestId("pending-invitations")).toHaveCount(0)
  const member = page.getByTestId("members").locator("tbody tr").filter({ hasText: s.pending_email })
  await expect(member).toContainText("架空 直した CRC")
  await expect(member).toContainText("招待中")
})
