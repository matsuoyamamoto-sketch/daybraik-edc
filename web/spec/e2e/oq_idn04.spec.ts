// OQ-IDN-04（DS-14 4.4。段階 21 の 21-1。2026-12-20 のユーザーの決定）: MCP で利用者の招待と権限の付与を一括で行う（UAT は plan → apply）。
// 別の試験 E2U（準備 edc:e2e:prepare）で、テストが DM の OAuth のアクセストークンで /mcp に user_plan → user_apply を送る（Claude Code の
// 実機は OQ-IDN-03）。1 回の plan に、付与（登録済みの人に MONITOR）・変更（施設 65 の CRC → 分担医師 SUBI。取り消し＋付与）・取り消し
// （MONITOR）・新しい人（登録のない人。本人確認待ち）を入れる。
//   - plan は何も変えず（user_list で確かめる）、apply で付与・取り消しがすぐ反映され、新しい人は本人確認待ちだけ（アカウントなし）
//   - DM が試験の利用者の画面で反映を見て、本人確認待ちの人の本人確認を記録して招待する（アカウントを作る流れは OQ-IDN-01）
//   - 監査証跡の画面で、付与・変更・取り消し・本人確認待ちが経路「MCP・AI 支援」で、招待が「画面・人の操作」で残る
// 本番での動き（申請だけ）は OQ-MCP-01（RSpec spec/requests/mcp_users_spec.rb）で確かめる
import { readFileSync } from "node:fs"
import { expect, test, type APIRequestContext, type BrowserContext, type Locator, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type Person = { login: string; email: string }
type Idn04 = {
  study: string
  site: string
  mcp_token: string
  members_path: string
  audit_path: string
  dm_cookie: Cookie
  dm: { login: string }
  mon: Person
  chg: Person
  leave: Person
  new: { email: string; name: string }
}
type Listed = { login: string; role: string; site: string | null; active: boolean }

const state = (): Idn04 => (JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as { oq_idn04: Idn04 }).oq_idn04

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

// MCP の tools/call（Streamable HTTP。ステートレスなので要求ごとに独立）。structuredContent を返す（oq_sys07.spec.ts と同じ）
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

// 有効な付与を「ログイン ID → ロール@施設」の形で（user_list は付与ごとの行）
async function grants(request: APIRequestContext, s: Idn04): Promise<Record<string, string[]>> {
  const list = (await mcpCall(request, s.mcp_token, "user_list", { study: s.study })) as { items: Listed[]; next_cursor: string | null }
  expect(list.next_cursor).toBeNull()
  const out: Record<string, string[]> = {}
  for (const i of list.items) (out[i.login] ??= []).push(i.site ? `${i.role}@${i.site}` : i.role)
  return out
}

// 一覧で行を選び、右のパネルを返す（パネルは行ごとに中身が入れ替わる。oq_sys07.spec.ts と同じ）
async function openRow(page: Page, row: Locator): Promise<Locator> {
  await row.click()
  const panel = page.getByTestId("audit-detail")
  await expect(panel).toContainText("日時（UTC）") // Drawer の根の要素は大きさがなく、toBeVisible では確かめられない
  return panel
}

test("OQ-IDN-04: MCP の user_plan → user_apply で付与・変更・取り消し・新しい人を一括で反映し、本人確認待ちの人を画面で本人確認して招待する。監査証跡に残る（URS-USR-004・007）", async ({
  page,
  context,
  baseURL,
  request,
}) => {
  test.setTimeout(180_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  const reason = "施設 65 の担当者の入れ替え（OQ-IDN-04 の MCP の一括）"
  const site = s.site
  const newLogin = s.new.email.toLowerCase() // 招待した人のログイン ID はメール（小文字。DS-02 3.1）

  // 1. 今の付与（MCP の user_list）: 付け替える人は施設 65 の CRC、取り消す人は MONITOR、付与する人は付与なし
  const before = await grants(request, s)
  expect(before[s.chg.login]).toEqual([`CRC@${site}`])
  expect(before[s.leave.login]).toEqual(["MONITOR"])
  expect(before[s.mon.login]).toBeUndefined()

  // 2. user_plan: 付与・変更（取り消し＋付与）・取り消し・新しい人。何も変えない
  const rows = [
    { action: "grant", email: s.mon.email, role: "MONITOR" },
    { action: "revoke", email: s.chg.email, role: "CRC", site },
    { action: "grant", email: s.chg.email, role: "SUBI", site },
    { action: "revoke", email: s.leave.email, role: "MONITOR" },
    { action: "grant", email: s.new.email, name: s.new.name, role: "CRC", site },
  ]
  const planned = await mcpCall(request, s.mcp_token, "user_plan", { study: s.study, rows, change_reason: reason })
  const plan = planned.plan as { plan_id: string; plan_digest: string; applicable: boolean; effect: string }
  expect(plan).toMatchObject({ applicable: true, effect: "direct" })
  expect(planned.summary).toEqual({ invite: 1, grant: 2, revoke: 2, unchanged: 0 })
  // 取り消し → 付与 → 本人確認待ちの順（適用の順と同じ）
  const changes = planned.changes as { op: string; path: string; summary: string }[]
  expect(changes.map((c) => [c.op, c.path])).toEqual([
    ["remove", `users/${s.chg.email}/CRC@${site}`],
    ["remove", `users/${s.leave.email}/MONITOR`],
    ["add", `users/${s.mon.email}/MONITOR`],
    ["add", `users/${s.chg.email}/SUBI@${site}`],
    ["add", `users/${s.new.email}/CRC@${site}`],
  ])
  expect(changes[4].summary).toContain("本人確認待ち")
  expect(await grants(request, s)).toEqual(before)

  // 3. user_apply（UAT は直接反映）: 付与・取り消しはすぐ効き、新しい人は付与もアカウントもない（本人確認待ちだけ）
  const applied = await mcpCall(request, s.mcp_token, "user_apply", { study: s.study, plan_id: plan.plan_id, plan_digest: plan.plan_digest })
  expect(applied).toMatchObject({ effect: "direct", ref: plan.plan_id })
  expect(String(applied.approval_url)).toMatch(new RegExp(`${s.members_path}$`))
  const after = await grants(request, s)
  expect(after[s.mon.login]).toEqual(["MONITOR"])
  expect(after[s.chg.login]).toEqual([`SUBI@${site}`])
  expect(after[s.leave.login]).toBeUndefined()
  expect(after[newLogin]).toBeUndefined()

  // 4. DM: ホームに本人確認待ちの件数。試験の利用者の画面で反映を見る
  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto("/")
  await expect(page.getByText("本人確認待ち 1")).toBeVisible()
  await page.goto(s.members_path)
  const members = page.getByTestId("members").locator("tbody tr")
  await expect(members.filter({ hasText: s.mon.login })).toHaveCount(1)
  await expect(members.filter({ hasText: s.mon.login })).toContainText("MONITOR")
  await expect(members.filter({ hasText: s.chg.login })).toHaveCount(1)
  await expect(members.filter({ hasText: s.chg.login })).toContainText("SUBI")
  await expect(members.filter({ hasText: s.chg.login })).toContainText(`${site} 架空病院 ${site}`)
  await expect(members.filter({ hasText: s.leave.login })).toHaveCount(0)
  await expect(members.filter({ hasText: newLogin })).toHaveCount(0)

  // 本人確認待ち: AI の一括の理由・ロール・施設・MCP の印。本人確認の方法を選ぶまで招待できない
  const pending = page.getByTestId("pending-invitations").locator("tbody tr").filter({ hasText: s.new.email })
  await expect(pending).toHaveCount(1)
  await expect(pending).toContainText(s.new.name)
  await expect(pending).toContainText("CRC（臨床研究コーディネーター）")
  await expect(pending).toContainText(`${site} 架空病院 ${site}`)
  await expect(pending).toContainText(reason)
  await expect(pending).toContainText("（MCP）")
  await pending.getByRole("button", { name: "本人確認して招待" }).click()
  const dialog = page.getByRole("dialog")
  await expect(dialog.getByTestId("pending-invite-submit")).toBeDisabled()
  await dialog.getByTestId("pending-verification-method").click()
  await page.getByRole("option", { name: "職員名簿・人事情報" }).click()
  await dialog.getByTestId("pending-invite-submit").click()
  await expect(page.getByText(`${s.new.email} を招待しました。本人に招待のメールを送りました。`)).toBeVisible()
  await expect(page.getByTestId("pending-invitations")).toHaveCount(0)
  const invited = members.filter({ hasText: newLogin })
  await expect(invited).toHaveCount(1)
  await expect(invited).toContainText(s.new.name)
  await expect(invited).toContainText("招待中")
  await expect(invited).toContainText("CRC")
  await expect(invited).toContainText(`${site} 架空病院 ${site}`)
  await page.goto("/")
  await expect(page.getByText("本人確認待ち 1")).toHaveCount(0)

  // 5. 監査証跡の画面（新しい順）: 付与・変更・取り消し・本人確認待ちは MCP・AI 支援（操作者は DM・理由・MCP の plan）
  await page.goto(s.audit_path)
  await expect(page.getByRole("heading", { name: "監査証跡" })).toBeVisible()
  const auditRows = page.getByTestId("audit-rows").locator("tbody tr")
  const auditRow = (action: string, target: string | null, route: string) => {
    const byAction = auditRows.filter({ hasText: action }).filter({ hasText: route })
    return target === null ? byAction : byAction.filter({ hasText: target })
  }
  const mcpChecks: { action: string; target: string; oldValue?: string[]; newValue: string[] }[] = [
    { action: "role_assignment.revoke", target: `${s.study}/${s.chg.login}/CRC`, oldValue: ['"role": "CRC"', '"revoked": false'], newValue: ['"revoked": true'] },
    { action: "role_assignment.grant", target: `${s.study}/${s.chg.login}/SUBI`, newValue: ['"role": "SUBI"', s.chg.login] },
    { action: "role_assignment.grant", target: `${s.study}/${s.mon.login}/MONITOR`, newValue: ['"role": "MONITOR"', s.mon.login] },
    { action: "role_assignment.revoke", target: `${s.study}/${s.leave.login}/MONITOR`, oldValue: ['"role": "MONITOR"', '"revoked": false'], newValue: ['"revoked": true'] },
    { action: "pending_invitation.create", target: "INV-", newValue: [s.new.email, s.new.name, '"role": "CRC"', `"site": "${site}"`] },
  ]
  for (const c of mcpChecks) {
    const row = auditRow(c.action, c.target, "MCP・AI 支援")
    await expect(row, `${c.action} ${c.target}`).toHaveCount(1)
    await expect(row).toContainText(reason)
    const panel = await openRow(page, row)
    await expect(panel).toContainText("MCP・AI 支援")
    await expect(panel).toContainText(s.dm.login)
    await expect(panel).toContainText(reason)
    await expect(panel).toContainText(plan.plan_id)
    for (const v of c.oldValue ?? []) await expect(panel.getByTestId("audit-old-value")).toContainText(v)
    for (const v of c.newValue) await expect(panel.getByTestId("audit-new-value")).toContainText(v)
    await page.keyboard.press("Escape")
  }
  // 適用の記録（件数）も MCP・AI 支援
  const bulk = auditRow("user_bulk.apply", null, "MCP・AI 支援")
  await expect(bulk).toHaveCount(1)
  const bulkPanel = await openRow(page, bulk)
  await expect(bulkPanel.getByTestId("audit-new-value")).toContainText(plan.plan_id)
  await expect(bulkPanel.getByTestId("audit-new-value")).toContainText('"invite": 1')
  await page.keyboard.press("Escape")

  // 招待は DM の画面の操作（画面・人の操作）: 本人確認待ちの行が招待済みになり、新しい人に CRC を付与
  const inviteRow = auditRow("pending_invitation.invite", "INV-", "画面・人の操作")
  await expect(inviteRow).toHaveCount(1)
  const invitePanel = await openRow(page, inviteRow)
  await expect(invitePanel).toContainText(s.dm.login)
  await expect(invitePanel.getByTestId("audit-old-value")).toContainText('"status": "pending"')
  await expect(invitePanel.getByTestId("audit-new-value")).toContainText('"status": "invited"')
  await expect(invitePanel.getByTestId("audit-new-value")).toContainText(newLogin)
  await page.keyboard.press("Escape")
  await expect(auditRow("role_assignment.grant", `${s.study}/${newLogin}/CRC`, "画面・人の操作")).toHaveCount(1)

  expect(errors).toEqual([])
})
