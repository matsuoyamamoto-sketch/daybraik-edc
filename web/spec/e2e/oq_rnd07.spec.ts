// OQ-RND-07（DS-14 4.4。段階 22。2026-12-21 のユーザーの選択「EDC の画面から」「表と図」）: 割付責任者（非盲検）が割付の
// 「シミュレーション」タブで版と想定（症例数・施設数・因子の水準の割合・くり返しの回数・シード値）を入れて依頼し、ジョブが R で
// 妥当性レポート（群間のバランスと予測可能性の表と図、レビュー済みの R との突き合わせ）を作り、新しいタブで開く。
//   準備（edc:e2e:prepare）: OQ-RND-06 と同じ試験 E2M（例の spec。最小化法）の別の割付責任者と、rand.unblinded_view のない DM
//   ジョブ: テストのサーバはジョブを動かさないため、画面の依頼が積むのと同じジョブをその場で流す（edc:e2e:simulations）
//   統計の妥当性の判断（想定と結果の読み方）は人の確かめ（OQ-RND-07 の手動の部分）。R の答えの分かる場合は RSpec spec/lib/r_simulate_spec.rb
import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext } from "@playwright/test"

type Cookie = { name: string; value: string }
type Rnd07 = { study: string; simulations_path: string; rand_cookie: Cookie; dm_cookie: Cookie }

const state = (): Rnd07 => (JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as { oq_rnd07: Rnd07 }).oq_rnd07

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

test.use({ actionTimeout: 30_000 })

test("OQ-RND-07: 割付責任者が想定を入れてシミュレーションを依頼し、群間のバランスと予測可能性の報告（表と図）を開く（URS-RND-011）", async ({
  page,
  context,
  baseURL,
}) => {
  test.setTimeout(240_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))

  // 1. rand.unblinded_view のない DM はタブを開けない
  await signIn(context, baseURL!, s.dm_cookie)
  expect((await page.request.get(s.simulations_path)).status()).toBe(403)

  // 2. 割付責任者がタブを開く: 版（入力に使っている u1）・因子と水準・既定の割合（同じ割合）
  await signIn(context, baseURL!, s.rand_cookie)
  await page.goto(s.simulations_path)
  await expect(page.getByTestId("unblinded-banner")).toContainText("非盲検")
  await expect(page.getByTestId("rand-tab-simulations")).toHaveAttribute("aria-selected", "true")
  await expect(page.getByTestId("sim-version")).toHaveValue("u1（最小化法）")
  const factors = page.getByTestId("sim-factors").locator("tbody tr")
  await expect(factors).toHaveCount(3)
  await expect(factors.nth(0)).toContainText("ECOG.ECOG101")
  await expect(factors.nth(1)).toContainText("性別")
  await expect(factors.nth(2)).toContainText("年齢（同意取得時）")
  for (const [item, code] of [["ECOG.ECOG101", "0"], ["DM.SEX", "F"], ["DM.AGE", ">=65"]]) {
    await expect(page.getByTestId(`sim-percent-${item}-${code}`)).toHaveValue("50")
    await expect(page.getByTestId(`sim-sum-${item}`)).toHaveText("合計 100%")
  }

  // 3. 想定を入れる。割合の合計が 100 でなければ断る
  await page.getByTestId("sim-subjects").fill("60")
  await page.getByTestId("sim-sites").fill("4")
  await page.getByTestId("sim-reps").fill("200")
  await page.getByTestId("sim-seed").fill("20261221")
  await page.getByTestId("sim-percent-DM.AGE-<65").fill("70")
  await page.getByTestId("sim-percent-DM.AGE->=65").fill("20")
  await expect(page.getByTestId("sim-sum-DM.AGE")).toHaveText("合計 90%")
  await page.getByTestId("sim-submit").click()
  await expect(page.getByRole("alert").filter({ hasText: "「年齢（同意取得時）」の割合の合計を 100 にしてください。" })).toBeVisible()
  await expect(page.getByTestId("simulations")).toHaveCount(0)

  // 4. 直して依頼する: 一覧に実行中の行（5 秒ごとに読み直す）
  await page.getByTestId("sim-percent-DM.AGE->=65").fill("30")
  await expect(page.getByTestId("sim-sum-DM.AGE")).toHaveText("合計 100%")
  await page.getByTestId("sim-submit").click()
  const notice = page.getByRole("status").filter({ hasText: /シミュレーション [0-9]+ を依頼しました/ })
  await expect(notice).toBeVisible()
  const id = ((await notice.textContent()) ?? "").match(/シミュレーション ([0-9]+) を依頼しました/)![1]
  const row = page.getByTestId(`sim-row-${id}`)
  await expect(page.getByTestId(`sim-status-${id}`)).toHaveText("実行中")
  await expect(row).toContainText("60 例・4 施設・200 回・シード値 20261221")
  await expect(row.locator("td").nth(3)).toHaveText("u1")
  await expect(page.getByTestId("sim-polling")).toBeVisible()

  // 5. ジョブ（R）: 1 回目のくり返しの割付をレビュー済みの r_verify.R が再計算して一致
  expect(rails(`edc:e2e:simulations[${s.study}]`)).toContain(`試験 ${s.study} のシミュレーション ${id}: done（規則の突き合わせ match）`)
  await expect(page.getByTestId(`sim-status-${id}`)).toHaveText("完了", { timeout: 15_000 })
  await expect(page.getByTestId(`sim-rule-${id}`)).toHaveText("一致")
  await expect(page.getByTestId("sim-polling")).toHaveCount(0)

  // 6. 報告を新しいタブで開く: 対象・設計・想定・群間のバランス（表と図）・予測可能性（2 つの当て方と偶然）・規則の確かめ
  const link = page.getByTestId(`sim-report-${id}`)
  const url = (await link.getAttribute("href"))!
  const [tab] = await Promise.all([context.waitForEvent("page"), link.click()])
  await tab.waitForLoadState()
  await expect(tab.locator("h1")).toHaveText("割付のシミュレーション（妥当性レポート）")
  const h2 = await tab.locator("h2").allTextContents()
  expect(h2).toEqual(["1. 対象", "2. 割付の設計", "3. 想定", "4. 群間のバランス", "5. 予測可能性", "6. 規則の確かめ（r_verify.R との突き合わせ）"])
  const text = (await tab.locator("body").textContent()) ?? ""
  for (const t of [s.study, "最小化法", "範囲（range）", "XY-123 群", "プラセボ群", "シード値 20261221", "収束戦略（施設の中）", "規則を知る人", "割付 60 件", "一致（違い 0）", "レビュー済みの 0.2"]) {
    expect(text).toContain(t)
  }
  expect(await tab.locator("svg").count()).toBeGreaterThanOrEqual(2)
  expect(await tab.locator("script").count()).toBe(0)
  await tab.close()
  const res = await page.request.get(url)
  expect(res.headers()["content-security-policy"]).toContain("default-src 'none'")
  expect(res.headers()["x-content-type-options"]).toBe("nosniff")
  expect(errors).toEqual([])
})
