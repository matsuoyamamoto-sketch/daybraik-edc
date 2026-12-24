// OQ-REG-01（DS-14 4.4。段階 20 の 20-4。2026-12-19 のユーザーの決定）: GCP と GCP 非適用の 2 つの架空の試験（準備 edc:e2e:prepare。
// 例の spec の regulatory_category だけを変えた E2G・E2N）で、規制区分で変わるもの（基本設計 3.6）が設定どおりに切り替わり、
// 区分によらず同じもの（監査証跡・アクセス制御）が両方に同じように効くことを確かめる。
//   変わるもの: 責任医師の電子署名（症例の署名の欄）・SDV（サイドバーの「SDV」）は GCP だけ既定で使う（DS-10 決定 6）。
//              施設を登録中にするには、GCP は契約の確認も要り、GCP 非適用は審査委員会の承認・長の許可と責任医師だけでよい
//   同じもの: CRC が入力完了の値を理由を付けて直すと、どちらの監査証跡にも前後の値・理由・経路が同じ形で残り、毎日の連鎖の検証が
//            どちらも合う。片方の試験の CRC は、もう片方の試験を開けない（存在を推測させない 404）
//   バックアップは DB ごとで区分によらないため、手動の OQ-AVL-01（復元テスト）で確かめる
import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type Arm = {
  oid: string
  study_path: string
  dm_form_path: string
  subject_path: string
  pending_site_path: string
  audit_path: string
  subject: string
  crc_cookie: Cookie
  pi_cookie: Cookie
  crc: { login: string }
}
// DM とモニターは両方の試験に付く 1 人（セッションも 1 つ）
type Reg01 = { gcp: Arm; non_gcp: Arm; dm_cookie: Cookie; monitor_cookie: Cookie }

const state = (): Reg01 => (JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as { oq_reg01: Reg01 }).oq_reg01

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

function auditVerify(): string {
  return execFileSync("bin/rails", ["edc:jobs:audit_verify"], {
    env: { ...process.env, RAILS_ENV: "test", EDC_DB_NAME: "edc_e2e", RAILS_LOG_LEVEL: "warn" },
    encoding: "utf8",
    timeout: 120_000,
  })
}

// CRC が入力完了の患者背景の性別を 男性 → 女性 に直す（入力完了の後は理由が要る）
async function changeSex(page: Page, arm: Arm, reason: string) {
  await page.goto(arm.dm_form_path)
  await page.getByRole("radio", { name: "女性" }).check()
  await page.getByTestId("DM_MAIN.1.SEX-reason").fill(reason)
  await page.getByTestId("form-save-complete").click()
  await expect(page.getByText("修正を保存しました（入力完了のまま）。")).toBeVisible()
}

test.use({ actionTimeout: 30_000 })

test("OQ-REG-01: GCP と GCP 非適用の試験で、署名・SDV・施設の登録の条件が区分どおりに切り替わり、監査証跡とアクセス制御は同じように効く（URS-REG-001・002）", async ({
  page,
  context,
  baseURL,
}) => {
  test.setTimeout(240_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))

  for (const [key, arm] of [
    ["gcp", s.gcp],
    ["non_gcp", s.non_gcp],
  ] as const) {
    const gcp = key === "gcp"
    const reason = `原資料との照合で性別の誤記を訂正（OQ-REG-01 ${gcp ? "GCP" : "GCP 非適用"}）`

    // 同じもの（監査証跡）: CRC が入力完了の値を理由を付けて直す
    await signIn(context, baseURL!, arm.crc_cookie)
    await changeSex(page, arm, reason)

    // 変わるもの（電子署名）: 責任医師の症例の画面に、署名の欄は GCP だけ
    await signIn(context, baseURL!, arm.pi_cookie)
    await page.goto(arm.subject_path)
    await expect(page.getByTestId("event-SCR")).toBeVisible()
    if (gcp) await expect(page.getByTestId("signature-card")).toBeVisible()
    else await expect(page.getByTestId("signature-card")).toHaveCount(0)

    // 変わるもの（SDV）: モニターのサイドバーの「SDV」は GCP だけ
    await signIn(context, baseURL!, s.monitor_cookie)
    await page.goto(arm.study_path)
    await expect(page.getByRole("link", { name: "症例", exact: true })).toBeVisible()
    await expect(page.getByRole("link", { name: "SDV", exact: true })).toHaveCount(gcp ? 1 : 0)

    // 変わるもの（施設の登録の条件）: 審査委員会の承認・長の許可・責任医師があり契約の印がない施設
    await signIn(context, baseURL!, s.dm_cookie)
    await page.goto(arm.pending_site_path)
    const enrolling = page.getByTestId("transitions").getByRole("listitem").filter({ hasText: "登録中" })
    if (gcp) {
      await expect(enrolling).toContainText("登録中 にする条件が足りません: 契約の確認。")
    } else {
      await expect(enrolling).toContainText("変えられます")
      await page.getByRole("combobox", { name: "変更後の状態", exact: true }).click()
      await page.getByRole("option", { name: "登録中" }).click()
      await page.getByRole("button", { name: "状態を変える" }).click()
      await expect(page.getByText("状態を 登録中 にしました。")).toBeVisible()
    }

    // 同じもの（監査証跡）: どちらの試験でも、値の変更が前後の値・理由・経路とともに残る
    await page.goto(arm.audit_path)
    const row = page.getByTestId("audit-rows").locator("tbody tr").filter({ hasText: "item_data.update" }).filter({ hasText: reason })
    await expect(row).toHaveCount(1)
    await expect(row).toContainText(arm.crc.login)
    await expect(row).toContainText("画面・人の操作")
    await row.click()
    const panel = page.getByTestId("audit-detail")
    await expect(panel.getByTestId("audit-old-value")).toHaveText("M")
    await expect(panel.getByTestId("audit-new-value")).toHaveText("F")
    await expect(panel).toContainText("日時（UTC）")
    await page.keyboard.press("Escape")
  }

  // 同じもの（アクセス制御）: 片方の試験の CRC は、もう片方の試験を開けない
  await signIn(context, baseURL!, s.gcp.crc_cookie)
  expect((await page.goto(s.non_gcp.study_path))?.status()).toBe(404)
  expect((await page.goto(s.gcp.study_path))?.status()).toBe(200)
  await signIn(context, baseURL!, s.non_gcp.crc_cookie)
  expect((await page.goto(s.gcp.study_path))?.status()).toBe(404)
  expect((await page.goto(s.non_gcp.study_path))?.status()).toBe(200)

  // 同じもの（監査証跡の連鎖）: 毎日の連鎖の検証は、どちらの試験も合う
  expect(auditVerify()).toMatch(/不一致 0・失敗 0/)

  expect(errors).toEqual([])
})
