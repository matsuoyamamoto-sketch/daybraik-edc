// 監査証跡の画面（DS-12 8 章）を jsdom で描画する: 監査証跡の一覧（値の前後・伏せ・パネル・「さらに読む」・検索の条件）、
// MCP の plan のパネル（JSON で読む）、署名の検証の記録。Inertia・fetch は代わりのもの
import { MantineProvider } from "@mantine/core"
import { fireEvent, render, screen, waitFor, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"
import type { AuditRow, AuditTrailProps, PlansProps, VerificationsProps } from "@/types/audit"

const { get, pageProps } = vi.hoisted(() => ({ get: vi.fn(), pageProps: { messages: {}, errors: {} } }))

vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: pageProps }),
  router: { get, post: vi.fn(), visit: vi.fn(), on: () => () => undefined },
}))

import AuditPlans from "@/pages/Audit/Plans"
import AuditTrail from "@/pages/Audit/Trail"
import AuditVerifications from "@/pages/Audit/Verifications"
import { TEXT_EN, TEXT_JA } from "./textMessages"

Object.assign(pageProps.messages, TEXT_JA) // 区切りと括弧（言葉のほかのキーはキーのまま出る）

const wrap = (node: ReactNode) => render(<MantineProvider env="test">{node}</MantineProvider>)

const tabs = {
  active: "trail",
  items: [
    { key: "trail", label: "監査証跡", url: "/studies/3/audit" },
    { key: "access", label: "アクセスログ", url: "/studies/3/audit/access" },
    { key: "verifications", label: "署名の検証", url: "/studies/3/audit/verifications" },
    { key: "plans", label: "MCP の plan", url: "/studies/3/audit/plans" },
  ],
}

const row = (seq: number, extra: Partial<AuditRow> = {}): AuditRow => ({
  seq, at: "2026-12-13 10:00（JST）", at_utc: "2026-12-13T01:00:00Z", actor: "demo.crc", actor_name: "デモ CRC",
  channel: "web", channel_label: "画面", origin: "human", origin_label: "人の操作", action: "item_data.update", action_label: "値の変更", action_description: "値の変更",
  target_type: "item_data", target_ref: "11-001/SCR/DM/DM_MAIN/1/SEX", subject_no: "11-001", event_oid: "SCR", event: "スクリーニング",
  form_oid: "DM", form: "患者背景", item_oid: "SEX", item: "性別", row_no: 1,
  // DB の記録と同じ形（変更前は版、変更後は出所と版も持つ。05_subjects.sql）
  old_value: { value: "M", state: "value", version: 1 }, new_value: { value: "F", state: "value", source: "entry", version: 2 }, masked: false,
  reason: "転記ミス", request_id: "req_01", mcp_plan_id: null, test_role: null, ...extra,
})

const trailProps = (rows: AuditRow[], next: number | null = null): AuditTrailProps => ({
  scope: "study", study: { id: 3, oid: "DEMO-003" }, tabs, filters: { order: "desc" },
  options: { forms: [{ value: "DM", label: "患者背景（DM）" }], items: { DM: [{ value: "SEX", label: "性別（SEX）" }] }, users: ["demo.crc"] },
  error: null, page: { rows, next_cursor: next },
})

const fetchMock = vi.fn()
beforeEach(() => {
  get.mockReset()
  fetchMock.mockReset()
  vi.stubGlobal("fetch", fetchMock)
})
afterEach(() => vi.unstubAllGlobals())

describe("監査証跡の一覧", () => {
  it("値の前後を出し、identifiable は伏せる。行を押すとパネルに文脈と plan へのリンク", () => {
    wrap(
      <AuditTrail
        {...trailProps([
          row(12, { mcp_plan_id: "pln_01ABCDEFGHJKMNPQRSTVWXYZ00", channel: "mcp", channel_label: "MCP", origin: "ai_assisted", origin_label: "AI 支援" }),
          row(11, { item_oid: "BRTHDAT", item: "生年月日", masked: true, old_value: null, new_value: null }),
        ])}
      />,
    )
    const first = screen.getByTestId("audit-row-12")
    expect((first).textContent).toContain("値の変更")
    expect((first).textContent).toContain("item_data.update")
    expect((first).textContent).toContain("MF")
    expect(within(screen.getByTestId("audit-row-11")).getByTestId("audit-masked")).toBeTruthy()

    fireEvent.click(first)
    const panel = screen.getByTestId("audit-detail")
    expect(document.querySelector<HTMLElement>(".mantine-Drawer-inner")?.style.top).toBe("56px") // ヘッダーの下から開く（段階 24-5）
    expect((panel).textContent).toContain("2026-12-13T01:00:00Z")
    expect((panel).textContent).toContain("性別（SEX）")
    expect((within(panel).getByTestId("audit-old-value")).textContent).toBe("M")
    expect((within(panel).getByTestId("audit-new-value")).textContent).toBe("F")
    const link = within(panel).getByRole("link", { name: "pln_01ABCDEFGHJKMNPQRSTVWXYZ00" })
    expect(link.getAttribute("href")).toBe("/studies/3/audit/plans?number=pln_01ABCDEFGHJKMNPQRSTVWXYZ00&state=all")
  })

  it("英語の画面では区切りを「, 」、括弧を半角にする（日本語は「・」と全角の括弧。2026-12-21）", () => {
    Object.assign(pageProps.messages, TEXT_EN)
    try {
      wrap(<AuditTrail {...trailProps([row(12, { channel: "mcp", channel_label: "MCP", origin: "ai_assisted", origin_label: "AI-assisted" })])} />)
      const first = screen.getByTestId("audit-row-12")
      expect(first.textContent).toContain("MCP, AI-assisted")
      fireEvent.click(first)
      const panel = screen.getByTestId("audit-detail")
      expect(panel.textContent).toContain("性別 (SEX)")
      expect(panel.textContent).toContain("MCP, AI-assisted")
      expect(panel.textContent).toContain("demo.crc (デモ CRC)")
      expect(panel.textContent).not.toContain("・") // 日時の「（JST）」はサーバが作る値
    } finally {
      Object.assign(pageProps.messages, TEXT_JA)
    }
  })

  it("テスト用の役で操作した記録には、操作者の下とパネルに印を出す（DS-01 5.7）", () => {
    wrap(<AuditTrail {...trailProps([row(8, { test_role: "T01/PI" }), row(7)])} />)
    expect(screen.getByTestId("audit-test-role-8")).toBeTruthy()
    expect(screen.queryByTestId("audit-test-role-7")).toBeNull()
    fireEvent.click(screen.getByTestId("audit-row-8"))
    expect(screen.getByTestId("audit-detail").textContent).toContain("audit.detail.test_role")
    fireEvent.click(screen.getByTestId("audit-row-7"))
    expect(screen.getByTestId("audit-detail").textContent).not.toContain("audit.detail.test_role")
  })

  it("JSON の値はパネルで整形して出す", () => {
    wrap(<AuditTrail {...trailProps([row(5, { action: "subject.register", action_label: "症例の登録", form_oid: null, item_oid: null, old_value: null, new_value: { status: "screening", site: "11" } })])} />)
    expect((screen.getByTestId("audit-row-5")).textContent).toContain('{"status":"screening","site":"11"}')
    fireEvent.click(screen.getByTestId("audit-row-5"))
    expect(screen.getByTestId("audit-new-value").textContent).toContain('"status": "screening"')
  })

  it("理由のない値の変更・行の削除は「入力完了の前（理由は不要）」と出し、ほかの操作は空のまま（DS-05 決定 13）", () => {
    wrap(
      <AuditTrail
        {...trailProps([
          row(14, { reason: null }),
          row(13, { action: "item_group_row.remove", action_label: "行の削除", item_oid: null, reason: null }),
          row(12, { action: "subject.register", action_label: "症例の登録", form_oid: null, item_oid: null, reason: null }),
        ])}
      />,
    )
    // この画面のテストは訳を読み込まないので、文言のキーで確かめる（文言は frontend.*.yml の form.reason_before_complete）
    expect(screen.getByTestId("audit-row-14").textContent).toContain("form.reason_before_complete")
    expect(screen.getByTestId("audit-row-13").textContent).toContain("form.reason_before_complete")
    expect(screen.getByTestId("audit-row-12").textContent).not.toContain("reason_before_complete")
    fireEvent.click(screen.getByTestId("audit-row-14"))
    expect(screen.getByTestId("audit-detail").textContent).toContain("form.reason_before_complete")
  })

  it("「さらに 100 件を読む」は同じ条件と続きの位置で JSON を読み、下に足す", async () => {
    fetchMock.mockResolvedValue({ ok: true, json: async () => ({ rows: [row(9)], next_cursor: null }) })
    wrap(<AuditTrail {...trailProps([row(12), row(10)], 10)} />)
    expect(screen.getAllByTestId(/^audit-row-/)).toHaveLength(2)
    fireEvent.click(screen.getByTestId("audit-more"))
    await waitFor(() => expect(screen.getByTestId("audit-row-9")).toBeTruthy())
    expect(screen.getAllByTestId(/^audit-row-/)).toHaveLength(3)
    expect(fetchMock.mock.calls[0][0]).toBe("/studies/3/audit?order=desc&cursor=10")
    expect(fetchMock.mock.calls[0][1]).toMatchObject({ headers: { Accept: "application/json" } })
    expect(screen.queryByTestId("audit-more")).toBeNull()
  })

  it("検索は空の条件を落として同じ URL に送る", () => {
    wrap(<AuditTrail {...trailProps([row(12)])} />)
    fireEvent.change(screen.getByTestId("audit-filter-subject"), { target: { value: "11-001" } })
    fireEvent.click(screen.getByTestId("audit-search"))
    expect(get).toHaveBeenCalledWith("/studies/3/audit", { order: "desc", subject: "11-001" }, { preserveState: true })
  })
})

describe("MCP の plan", () => {
  const props: PlansProps = {
    scope: "study", study: { id: 3, oid: "DEMO-003" }, tabs: { ...tabs, active: "plans" }, filters: { state: "active" }, error: null,
    options: { states: [{ value: "active", label: "適用済み・有効期限内" }], tools: ["spec_plan"], users: [] },
    rows: [
      { id: 7, number: "pln_01ABCDEFGHJKMNPQRSTVWXYZ07", tool: "spec_plan", effect: "direct", effect_label: "直接", env: "dev", creator: "demo.dm",
        created_at: "2026-12-13 10:00（JST）", applied_at: "", state: "not_applicable", state_label: "適用できない（エラーあり）", error_count: 1, warning_count: 0 },
    ],
    list: { total: 1, page: 1, per_page: 100 },
    urls: { index: "/studies/3/audit/plans", plan: "/studies/3/audit/plans/:id" },
  }

  it("行を押すと plan を JSON で読み、検証の結果と計算した変更を出す", async () => {
    fetchMock.mockResolvedValue({
      ok: true,
      json: async () => ({
        plan: { ...props.rows[0], client: "claude-code", digest: "sha256:ab", request_id: "req_1", applied_request_id: null, expires_at: "2026-12-13 10:30（JST）",
          errors: [{ severity: "error", path: "forms[0]", message: "架空の誤り" }], warnings: [], changes: "[\n  {}\n]", truncated: null },
      }),
    })
    wrap(<AuditPlans {...props} />)
    expect((screen.getByTestId("plan-row-7")).textContent).toContain("適用できない（エラーあり）")
    fireEvent.click(screen.getByTestId("plan-row-7"))
    await waitFor(() => expect(screen.getByTestId("plan-panel")).toBeTruthy())
    expect(fetchMock.mock.calls[0][0]).toBe("/studies/3/audit/plans/7")
    expect((screen.getByTestId("plan-panel")).textContent).toContain("架空の誤り")
    expect(screen.getByTestId("plan-changes").textContent).toContain("{}")
  })
})

describe("署名の検証の記録", () => {
  it("種類・実行者・数・結果・一致しない署名の ID を並べる", () => {
    const props: VerificationsProps = {
      scope: "study", study: { id: 3, oid: "DEMO-003" }, tabs: { ...tabs, active: "verifications" },
      rows: [
        { id: 2, kind: "manual", kind_label: "求めたとき", at: "2026-12-13 10:00（JST）", by: "demo.dm", checked: 5, mismatches: 1, ids: [41], result: "mismatch", result_label: "不一致" },
        { id: 1, kind: "nightly", kind_label: "毎晩", at: "2026-12-13 02:00（JST）", by: "system", checked: 5, mismatches: 0, ids: [], result: "match", result_label: "一致" },
      ],
      list: { total: 2, page: 1, per_page: 100 },
      urls: { verify: "/studies/3/audit/verifications", index: "/studies/3/audit/verifications" },
    }
    wrap(<AuditVerifications {...props} />)
    expect((screen.getByTestId("verification-row-2")).textContent).toContain("求めたとき")
    expect((screen.getByTestId("verification-row-2")).textContent).toContain("41")
    expect((screen.getByTestId("verification-row-1")).textContent).toContain("一致")
    expect(screen.getByTestId("verify-now")).toBeTruthy()
  })
})
