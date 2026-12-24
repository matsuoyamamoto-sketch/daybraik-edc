// OQ-SB-03（DS-14 4.4。段階 21 の 21-2。2026-12-20 のユーザーの決定）: 架空の試験 EX-001 の spec（studies/EX-001/EX-001_spec.yaml。AI 生成の
// 印つき）を UAT に取り込み、画面と spec_get に spec どおりに出ることを、spec のない試験 E2X（準備 edc:e2e:prepare。EX-001 の試験 OID だけを
// 書き換えたファイル）で確かめる。
//   DM: 画面で取り込む（plan → 適用。AI 生成の要素 143 件は未レビュー）→ LEAD_DM: まとめてレビュー → DM: UAT に展開（u1）
//   DM（日本語）: 版の詳細のビューアーで、分類ごとの代表（Visit の種類・窓・繰り返し、Visit × フォーム、繰り返しの項目グループ、条件付き表示、
//     自動計算、identifiable、ヘルプ、コードリストと割付の群、エディットチェックの数）を見る
//   英語の利用者（MONITOR）: 同じ版が英語の文言で出る
//   MCP の spec_get（DM のトークン）: 下書きと UAT の版が、取り込んだファイルを文字まで同じに返す（SDTM・CDASH の属性を含む。どちらも
//   ビューアーには出さない。CDASH は aCRF の注釈で OQ-SB-04）
// spec の全要素との突き合わせ（日本語・英語、違いが 0）は RSpec spec/requests/spec_fidelity_spec.rb
import { readFileSync } from "node:fs"
import { expect, test, type APIRequestContext, type BrowserContext, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type Sb03 = {
  study: string
  study_path: string
  spec_file: string
  mcp_token: string
  dm_cookie: Cookie
  lead_cookie: Cookie
  en_cookie: Cookie
}

const state = (): Sb03 => (JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as { oq_sb03: Sb03 }).oq_sb03

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

// MCP の tools/call（oq_sys07.spec.ts と同じ）。structuredContent を返す
let rpcId = 0
async function mcpCall(request: APIRequestContext, token: string, name: string, args: Record<string, unknown>) {
  const res = await request.post("/mcp", {
    headers: {
      Authorization: `Bearer ${token}`,
      Accept: "application/json, text/event-stream",
      "Content-Type": "application/json",
      "MCP-Protocol-Version": "2025-06-18",
      "User-Agent": "claude-code/e2e",
    },
    data: { jsonrpc: "2.0", id: ++rpcId, method: "tools/call", params: { name, arguments: args } },
  })
  expect(res.status()).toBe(200)
  const body = (await res.json()) as { result: { isError?: boolean; structuredContent: Record<string, unknown> } }
  expect(body.result.isError, JSON.stringify(body).slice(0, 1500)).toBeFalsy()
  return body.result.structuredContent
}

async function openForm(page: Page, oid: string) {
  await page.getByTestId("viewer-tab-forms").click()
  await page.getByTestId(`spec-form-${oid}`).click()
}

test("OQ-SB-03: EX-001 の spec を取り込み、レビューして UAT に展開すると、ビューアー（日本語・英語）と spec_get に spec どおりに出る（URS-CRF-001・004〜007・009、URS-REG-003）", async ({
  page,
  context,
  baseURL,
  request,
}) => {
  test.setTimeout(240_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  const yaml = readFileSync(s.spec_file, "utf8")

  // 1. DM: spec のファイルを取り込む（差分の確認 → 適用）。AI 生成の要素が未レビューのうちは UAT に展開できない
  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto(`${s.study_path}/import`)
  const [chooser] = await Promise.all([page.waitForEvent("filechooser"), page.getByLabel("YAML ファイル").click()])
  await chooser.setFiles(s.spec_file)
  await page.getByLabel("変更理由（5〜1000 文字。監査証跡に残る）").fill("プロトコル EX-001 第 1.0 版からの作成（OQ-SB-03）")
  await page.getByRole("button", { name: "差分を確認する" }).click()
  await expect(page.getByRole("heading", { name: `${s.study} の spec の差分の確認` })).toBeVisible()
  await expect(page.getByRole("row", { name: /^件数 / })).toContainText("フォーム 16・項目 84・チェック 43・AI 生成 143")
  await expect(page.getByRole("row", { name: /^適用後の未レビュー / })).toContainText("143")
  await page.getByTestId("apply").click()
  await expect(page.getByText("改訂 r1 を作りました。")).toBeVisible()
  await expect(page.getByTestId("deploy-blocked")).toBeVisible()
  await expect(page.getByTestId("deploy-submit")).toBeDisabled()

  // 2. LEAD_DM: 「AI の変更とレビュー」で未レビューをまとめてレビュー済みにする
  await signIn(context, baseURL!, s.lead_cookie)
  await page.goto(`${s.study_path}/versions/r1`)
  await page.getByRole("tab", { name: /AI の変更とレビュー/ }).click()
  await expect(page.getByTestId("ai-changes-count")).toContainText("未レビュー 143 件")
  await page.getByTestId("ai-approve-all").click()
  await page.getByTestId("ai-approve-all-confirm").click()
  await expect(page.getByTestId("ai-changes-count")).toContainText("未レビュー 0 件")

  // 3. DM: UAT に展開する（u1）
  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto(`${s.study_path}/versions/r1`)
  await page.getByLabel("リリースの説明（5〜1000 文字）").fill("EX-001 の最初の UAT 展開（OQ-SB-03）")
  await page.getByTestId("deploy-submit").click()
  await expect(page.getByText(/UAT 版 u1 を作り、UAT のフォームを付け替えました。/)).toBeVisible()

  // 4. DM（日本語）: UAT の版のビューアー
  await page.goto(`${s.study_path}/versions/u1`)
  await page.getByTestId("viewer-tab-overview").click()
  // Visit（7 つ。追跡調査は 20 回まで繰り返す長期追跡、腫瘍評価は割付日を起点に 8 週ごと）と Visit × フォーム
  await expect(page.getByTestId("spec-events").locator("tbody tr")).toHaveCount(7)
  const fu = page.getByTestId("spec-event-FU")
  await expect(fu).toContainText("追跡調査（12 週ごと）")
  await expect(fu).toContainText("追跡")
  await expect(fu).toContainText("繰り返し（最大 20 回）")
  await expect(page.getByTestId("spec-event-TA")).toContainText("割付日 を起点に Day 57（−7〜＋7 日）、以降 56 日ごと")
  // Visit × フォーム: 生存追跡（SURV）は追跡調査の Visit（FU。7 つの Visit の 6 番目）だけ
  const surv = page.getByTestId("spec-matrix").getByRole("row").filter({ hasText: "生存追跡" })
  await expect(surv.getByRole("cell")).toHaveText(["SURV 生存追跡", "", "", "", "", "", "●", ""])

  // フォーム: 有害事象の繰り返しの項目グループ、条件付き表示（読める形と元の式）
  await openForm(page, "AE")
  await expect(page.getByTestId("spec-form")).toContainText("繰り返し（行を足して入力）")
  const aesdth = page.getByTestId("spec-item-AE.AESDTH")
  await expect(aesdth).toContainText("死亡")
  await expect(aesdth).toContainText("「重篤」 = はい（Y）")
  await expect(aesdth).toContainText("AE.AESER == 'Y'")
  // identifiable（生年月日）とヘルプ、自動計算（年齢）
  await openForm(page, "DM")
  const brth = page.getByTestId("spec-item-DM.BRTHDAT")
  await expect(brth).toContainText("個人特定")
  await expect(brth).toContainText("ヘルプ: 日が不明の場合は UN と入力")
  await expect(page.getByTestId("spec-item-DM.AGE")).toContainText("age(DM.BRTHDAT, IC.DSSTDAT)")
  // SDTM の属性は画面に出さない（SDTM は EDC の外）
  await expect(page.getByTestId("spec-form")).not.toContainText("SDTM")

  // コードリスト（spec の 22 と、割付の群から自動で作る CL.ARM）
  await page.getByTestId("viewer-tab-codelists").click()
  await expect(page.getByTestId("spec-codelist-CL.DTHCAUS")).toContainText("原疾患の進行")
  await expect(page.getByTestId("spec-codelist-auto-CL.ARM")).toBeVisible()
  await expect(page.getByTestId("spec-codelist-CL.ARM")).toContainText("プラセボ群")
  // エディットチェック（43）
  await page.getByTestId("viewer-tab-checks").click()
  await expect(page.getByTestId("spec-checks").locator("tbody tr")).toHaveCount(43)

  // 5. 英語の利用者: 同じ版が英語の文言で出る
  await signIn(context, baseURL!, s.en_cookie)
  await page.goto(`${s.study_path}/versions/u1`)
  await page.getByTestId("viewer-tab-overview").click()
  const fuEn = page.getByTestId("spec-event-FU")
  await expect(fuEn).toContainText("Follow-up (Every 12 Weeks)")
  await expect(fuEn).toContainText("Repeating (up to 20)")
  await expect(page.getByTestId("spec-event-TA")).toContainText("Day 57 from Randomization date (-7 to +7 days), then every 56 days")
  await openForm(page, "AE")
  await expect(page.getByTestId("spec-form")).toContainText("Adverse Events")
  await expect(page.getByTestId("spec-item-AE.AESDTH")).toContainText("Results in Death")
  await expect(page.getByTestId("spec-item-AE.AESDTH")).toContainText("[Serious] = Yes (Y)")
  await page.getByTestId("viewer-tab-codelists").click()
  await expect(page.getByTestId("spec-codelist-CL.DTHCAUS")).toContainText("Disease Progression")
  await expect(page.getByTestId("spec-codelist-CL.ARM")).toContainText("Placebo")

  // 6. spec_get（MCP）: 下書き・UAT の版とも、取り込んだファイルを文字まで同じに返す（SDTM・CDASH の属性を含む）
  for (const [label, shown] of [
    ["draft", "r1"],
    ["uat", "u1"],
  ]) {
    const got = await mcpCall(request, s.mcp_token, "spec_get", { study: s.study, version: label })
    expect(got.version).toBe(shown)
    expect(got.spec_yaml).toBe(yaml)
    expect(String(got.spec_yaml)).toContain("sdtm: [{domain: AE, variable: AESER}]")
    expect(String(got.spec_yaml)).toContain("cdash: AESER")
  }

  expect(errors).toEqual([])
})
