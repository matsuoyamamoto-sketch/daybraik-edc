// OQ-SYS-07（DS-14 4.4。段階 20 の 20-2。2026-12-19 のユーザーの決定）: 画面・MCP・システムの 3 つの経路で、監査証跡に操作者・日時
// （UTC とタイムゾーン）・内容・前後の値・理由・経路・発生源が入り、変更の前の値が残ることを、別の試験 E2A（準備 edc:e2e:prepare）で確かめる。
//   - 画面（人の操作）: CRC が入力完了の ECOG の値を理由を付けて直す（item_data.update）
//   - MCP（AI 支援）: テストが DM の OAuth のアクセストークンで /mcp に site_plan → site_apply を送り、施設名を理由を付けて変える
//     （study_site.update。Claude Code の実機は OQ-IDN-03）
//   - システム: DM が画面でデータの CSV を依頼し、定期処理（edc:jobs:exports。テストのサーバはジョブを動かさない）が作る（export.complete）
// DM が監査証跡の画面で 3 つの行のパネル（経路・発生源・操作者・日時と UTC・前後の値・理由・MCP の plan）を見て、監査証跡の CSV
// （記録の出力。15-6）で操作した人のタイムゾーン（ACTOR_TZ）と、UTC と現地の日時が合うことを確かめる
import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { expect, test, type APIRequestContext, type BrowserContext, type Locator, type Page } from "@playwright/test"
import { downloadZip, zipEntry } from "./zip"

type Cookie = { name: string; value: string }
type Sys07 = {
  study: string
  subject: string
  site: string
  site_name: string
  mcp_token: string
  form_path: string
  audit_path: string
  exports_path: string
  dm_cookie: Cookie
  crc_cookie: Cookie
  dm: { login: string }
  crc: { login: string }
}

const state = (): Sys07 => (JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as { oq_sys07: Sys07 }).oq_sys07

function runExportJobs() {
  execFileSync("bin/rails", ["edc:jobs:exports"], {
    env: { ...process.env, RAILS_ENV: "test", EDC_DB_NAME: "edc_e2e", RAILS_LOG_LEVEL: "warn" },
    stdio: ["ignore", "inherit", "inherit"],
    timeout: 90_000,
  })
}

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

// MCP の tools/call（Streamable HTTP。ステートレスなので要求ごとに独立）。structuredContent を返す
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

// RFC 4180 の CSV（引用符の中のカンマ・改行・二重の引用符）を、見出しをキーにした行に読む
function parseCsv(text: string): Record<string, string>[] {
  const rows: string[][] = []
  let row: string[] = []
  let cell = ""
  let quoted = false
  for (let i = 0; i < text.length; i++) {
    const ch = text[i]
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') {
        cell += '"'
        i++
      } else if (ch === '"') quoted = false
      else cell += ch
    } else if (ch === '"') quoted = true
    else if (ch === ",") {
      row.push(cell)
      cell = ""
    } else if (ch === "\r" && text[i + 1] === "\n") {
      row.push(cell)
      rows.push(row)
      row = []
      cell = ""
      i++
    } else cell += ch
  }
  if (cell !== "" || row.length > 0) rows.push([...row, cell])
  const [head, ...body] = rows
  return body.map((r) => Object.fromEntries(head.map((h, i) => [h, r[i] ?? ""])))
}

// 一覧で行を選び、右のパネルを返す（パネルは行ごとに中身が入れ替わる）
async function openRow(page: Page, row: Locator): Promise<Locator> {
  await row.click()
  const panel = page.getByTestId("audit-detail")
  await expect(panel).toContainText("日時（UTC）") // Drawer の根の要素は大きさがなく、toBeVisible では確かめられない
  return panel
}

// 「YYYY-MM-DD HH:MM:SS」の現地の日時が、UTC の日時を +9 時間（Asia/Tokyo）したものと同じ
function tokyo(utc: string): string {
  const d = new Date(new Date(utc).getTime() + 9 * 3600_000)
  return d.toISOString().slice(0, 19).replace("T", " ")
}

test("OQ-SYS-07: 画面・MCP・システムの 3 つの経路で、監査証跡に操作者・日時（UTC とタイムゾーン）・前後の値・理由・経路・発生源が入る（URS-AUD-002・004）", async ({
  page,
  context,
  baseURL,
  request,
}) => {
  test.setTimeout(240_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  const formReason = "原資料との照合で ECOG の誤記を訂正（OQ-SYS-07）"
  const siteReason = "施設名の変更（OQ-SYS-07 の MCP の経路）"
  const newSiteName = `${s.site_name}（MCP で改名）`

  // 1. 画面（人の操作）: CRC が入力完了の ECOG を 0 → 1 に直す（入力完了の後の修正は理由が要る）
  await signIn(context, baseURL!, s.crc_cookie)
  await page.goto(s.form_path)
  await page.getByRole("radio", { name: /^1: / }).check()
  await page.getByTestId("ECOG_MAIN.1.ECOG101-reason").fill(formReason)
  await page.getByTestId("form-save-complete").click()
  await expect(page.getByText("修正を保存しました（入力完了のまま）。")).toBeVisible()

  // 2. MCP（AI 支援）: DM のトークンで site_plan（何も変えない）→ site_apply（UAT は直接反映）
  const planned = await mcpCall(request, s.mcp_token, "site_plan", {
    study: s.study,
    rows: [{ site: s.site, name: { ja: newSiteName } }],
    change_reason: siteReason,
  })
  const plan = planned.plan as { plan_id: string; plan_digest: string; applicable: boolean; effect: string }
  expect(plan).toMatchObject({ applicable: true, effect: "direct" })
  expect(planned.summary).toMatchObject({ change: 1 })
  const applied = await mcpCall(request, s.mcp_token, "site_apply", { study: s.study, plan_id: plan.plan_id, plan_digest: plan.plan_digest })
  expect(applied).toMatchObject({ effect: "direct", ref: plan.plan_id })

  // 3. システム: DM がデータの CSV を依頼し、定期処理が作る
  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto(s.exports_path)
  await page.getByTestId("export-submit").click()
  await expect(page.getByText(/出力を依頼しました（exp_/)).toBeVisible()
  const job = page.getByTestId("export-jobs").locator("tbody tr").first()
  runExportJobs()
  await expect(job.getByTestId("export-status")).toHaveText("完了", { timeout: 15_000 })

  // 4. 監査証跡の画面で 3 つの経路の行を見る（新しい順）
  await page.goto(s.audit_path)
  await expect(page.getByRole("heading", { name: "監査証跡" })).toBeVisible()
  const rows = page.getByTestId("audit-rows").locator("tbody tr")

  // システム: 出力の完了は経路 system・発生源 system。操作者は依頼した DM（DS-12 7.3）
  const sysRow = rows.filter({ hasText: "export.complete" }).first()
  await expect(sysRow).toContainText("システム・システム")
  let panel = await openRow(page, sysRow)
  await expect(panel).toContainText("経路")
  await expect(panel).toContainText("システム・システム")
  await expect(panel).toContainText(s.dm.login)
  await expect(panel).toContainText(/\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}（JST）/)
  await expect(panel).toContainText(/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z/)
  await page.keyboard.press("Escape")

  // MCP: 施設名の変更は経路 mcp・発生源 AI 支援。前の名前が変更前に残り、理由と MCP の plan が付く
  const mcpRow = rows.filter({ hasText: "study_site.update" }).filter({ hasText: "MCP・AI 支援" }).first()
  await expect(mcpRow).toBeVisible()
  panel = await openRow(page, mcpRow)
  await expect(panel).toContainText("MCP・AI 支援")
  await expect(panel).toContainText(s.dm.login)
  await expect(panel.getByTestId("audit-old-value")).toContainText(s.site_name)
  await expect(panel.getByTestId("audit-old-value")).not.toContainText("MCP で改名")
  await expect(panel.getByTestId("audit-new-value")).toContainText(newSiteName)
  await expect(panel).toContainText(siteReason)
  await expect(panel).toContainText(plan.plan_id)
  await page.keyboard.press("Escape")

  // 画面: ECOG の値の変更は経路 web・発生源 人の操作。変更前 0・変更後 1 と理由
  const webRow = rows.filter({ hasText: "item_data.update" }).filter({ hasText: "画面・人の操作" }).first()
  await expect(webRow).toBeVisible()
  panel = await openRow(page, webRow)
  await expect(panel).toContainText(s.crc.login)
  await expect(panel).toContainText(s.subject)
  await expect(panel).toContainText("ECOG101")
  await expect(panel.getByTestId("audit-old-value")).toHaveText("0")
  await expect(panel.getByTestId("audit-new-value")).toHaveText("1")
  await expect(panel).toContainText(formReason)
  await page.keyboard.press("Escape")

  // 5. 監査証跡の CSV（記録の出力。15-6）: 操作した人のタイムゾーンと、UTC・現地の日時
  await page.getByTestId("audit-export").click()
  await page.getByTestId("audit-export-submit").click()
  await expect(page.getByText(/出力を依頼しました（exp_/)).toBeVisible()
  const auditJob = page.getByTestId("export-jobs").locator("tbody tr").first()
  await expect(auditJob).toContainText("監査証跡")
  runExportJobs()
  await expect(auditJob.getByTestId("export-status")).toHaveText("完了", { timeout: 15_000 })
  const zip = await downloadZip(auditJob)
  const audit = parseCsv(zipEntry(zip, "csv/records/AUDIT.csv").toString("utf8").replace(/^\uFEFF/, ""))
  const find = (action: string, channel: string) => {
    const hit = audit.filter((r) => r.ACTION === action && r.CHANNEL === channel)
    expect(hit.length, `${action}（${channel}）`).toBeGreaterThan(0)
    return hit[hit.length - 1]
  }
  const web = find("item_data.update", "web")
  const mcp = find("study_site.update", "mcp")
  const sys = find("export.complete", "system")
  expect(web).toMatchObject({ ORIGIN: "human", ACTOR_LOGIN: s.crc.login, ACTOR_TZ: "Asia/Tokyo", SUBJID: s.subject, ITEM_OID: "ECOG101", REASON: formReason })
  expect(JSON.parse(web.OLD_VALUE)).toMatchObject({ value: "0" })
  expect(JSON.parse(web.NEW_VALUE)).toMatchObject({ value: "1" })
  expect(mcp).toMatchObject({ ORIGIN: "ai_assisted", ACTOR_LOGIN: s.dm.login, ACTOR_TZ: "Asia/Tokyo", REASON: siteReason, MCP_PLAN_ID: plan.plan_id })
  expect(mcp.OLD_VALUE).toContain(s.site_name)
  expect(mcp.NEW_VALUE).toContain(newSiteName)
  expect(sys).toMatchObject({ ORIGIN: "system", ACTOR_LOGIN: s.dm.login, ACTOR_TZ: "Asia/Tokyo" })
  for (const r of [web, mcp, sys]) {
    expect(r.OCCURRED_UTC).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{6}Z$/)
    expect(r.OCCURRED_LOCAL).toBe(tokyo(r.OCCURRED_UTC))
    expect(r.REQUEST_ID).toMatch(/^req_/)
  }
  // 3 つの操作は起きた順に番号が付く（画面 → MCP → システム）
  expect(Number(web.SEQ)).toBeLessThan(Number(mcp.SEQ))
  expect(Number(mcp.SEQ)).toBeLessThan(Number(sys.SEQ))

  expect(errors).toEqual([])
})
