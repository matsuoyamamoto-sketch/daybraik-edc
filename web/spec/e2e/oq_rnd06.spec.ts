// OQ-RND-06（DS-14 4.4。段階 21 の 21-4。2026-12-20 のユーザーの決定）: 毎晩の割付の再計算（リプレイ検証）が rand_verifications に
// 記録され、割付の記録を書き換えると不一致になることを、割付責任者（非盲検）の「リプレイ検証」のタブで確かめる。
//   準備（edc:e2e:prepare）: 別の試験 E2M（例の spec。最小化法）に割付 4 例と割付責任者
//   毎晩: テストのサーバとタスクはジョブを動かさないため、毎晩の処理（edc:jobs:rand_verify）が積むのと同じジョブを、この試験だけ
//         その場で流す（edc:e2e:rand_verify）。R はレビュー済みの r_verify.R を Rscript で動かす（本番の r-verify のイメージは手動の OQ-RND-10）
//   不一致: 管理タスクの接続でトリガを止めて、割付順 2 の群を別の群に書き換える（edc:e2e:tamper_allocation。DB を直に書き換えられた場面）
//   知らせのメールの宛先と本文（群・症例番号・割付番号を書かない）は RSpec spec/services/randomization_spec.rb（このサーバはメールを送らない）
import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext, type Locator, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type Rnd06 = { study: string; verifications_path: string; rand_cookie: Cookie }

const state = (): Rnd06 => (JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as { oq_rnd06: Rnd06 }).oq_rnd06

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

function rails(task: string): string {
  return execFileSync("bin/rails", [task], {
    env: { ...process.env, RAILS_ENV: "test", EDC_DB_NAME: "edc_e2e", RAILS_LOG_LEVEL: "warn" },
    encoding: "utf8",
    timeout: 180_000,
  })
}

// 一覧の 1 行（新しい順）: 日時・種類・実行者・割付数・結果・最初に違った割付順・報告
async function expectRow(row: Locator, kind: string, result: string, firstMismatch: string) {
  const cells = row.locator("td")
  await expect(cells.nth(1)).toHaveText(kind)
  await expect(cells.nth(2)).toHaveText("システム")
  await expect(cells.nth(3)).toHaveText("4")
  await expect(cells.nth(4)).toHaveText(result)
  await expect(cells.nth(5)).toHaveText(firstMismatch)
}

async function openReport(page: Page, row: Locator): Promise<string> {
  await row.getByText("報告を見る").click()
  const report = page.getByTestId("verify-report")
  await expect(report).toBeVisible()
  return (await report.textContent()) ?? ""
}

test.use({ actionTimeout: 30_000 })

test("OQ-RND-06: 毎晩の割付の再計算が記録され、割付の記録の群を書き換えると不一致と最初に違った割付順が記録される（URS-RND-007）", async ({
  page,
  context,
  baseURL,
}) => {
  test.setTimeout(240_000) // 定期処理と管理タスク（bin/rails）を 3 回動かす
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))

  // 1. 毎晩の検証: 記録のとおりなら一致
  expect(rails(`edc:e2e:rand_verify[${s.study}]`)).toContain(`試験 ${s.study} の割付 R1 の毎晩の検証: match（割付 4 件、最初に違った割付順 -）`)
  await signIn(context, baseURL!, s.rand_cookie)
  await page.goto(s.verifications_path)
  await expect(page.getByTestId("unblinded-banner")).toContainText("非盲検")
  const rows = page.getByTestId("verifications").locator("tbody tr")
  await expect(rows).toHaveCount(1)
  await expectRow(rows.nth(0), "毎晩", "一致", "")
  const ok = await openReport(page, rows.nth(0))
  for (const line of ["種類: nightly", "（system）", "記録: 割付 4 件（試験の割付順 4 まで）", "（レビュー済みの 0.2）", "終了コード: 0"]) {
    expect(ok).toContain(line)
  }
  expect(ok).toMatch(/^OK {2}\[R\] r_verify\.R 0\.2/m)
  expect(ok).not.toContain("NG")

  // 2. DB の割付の記録の群を 1 件書き換える（割付順 2）
  const tampered = rails(`edc:e2e:tamper_allocation[${s.study},2]`)
  const [, before, after] = tampered.match(/割付順 2 の群を ([A-Z]+) から ([A-Z]+) に書き換えました/) ?? []
  expect(before).toBeTruthy()
  expect(after).not.toBe(before)

  // 3. もう一度、毎晩の検証: 不一致。最初に違った割付順は 2（ほかの割付は記録のとおり）
  expect(rails(`edc:e2e:rand_verify[${s.study}]`)).toContain(`試験 ${s.study} の割付 R1 の毎晩の検証: mismatch（割付 4 件、最初に違った割付順 2）`)
  await page.goto(s.verifications_path)
  await expect(rows).toHaveCount(2)
  await expectRow(rows.nth(0), "毎晩", "不一致", "2")
  await expectRow(rows.nth(1), "毎晩", "一致", "")
  const ng = await openReport(page, rows.nth(0))
  await expect(page.getByText("最初に違った割付順: 2")).toBeVisible()
  expect(ng).toContain("終了コード: 1")
  expect(ng).toMatch(new RegExp(`^NG {2}\\[R\\] 試験 [0-9]+ 割付順 2（[^）]+）: arm が違います（記録 "${after}"、再計算 "${before}"）$`, "m"))
  expect(ng).toMatch(/^NG {2}\[R\] 1 件の違い（割付 4 件）$/m)
  expect(errors).toEqual([])
})
