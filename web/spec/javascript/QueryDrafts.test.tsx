// AI の下書きの承認の画面（pages/QueryDrafts/Index.tsx。DS-07 7.2）を jsdom で描画する: 行から下書きのパネルを JSON で読み、
// 根拠の「変わった」を示す。そのまま承認・直した文面の警告を確かめてから承認・理由を書いて却下。Inertia・fetch・postJson は代わりのもの
import { MantineProvider } from "@mantine/core"
import { fireEvent, render, screen, waitFor } from "@testing-library/react"
import type { ReactNode } from "react"
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"
import type { DraftDetail, QueryDraftsIndexProps } from "@/types/queries"

const { post, get, postJson, pageProps } = vi.hoisted(() => ({
  post: vi.fn(),
  get: vi.fn(),
  postJson: vi.fn(),
  pageProps: { messages: {}, errors: {} as Record<string, string> },
}))

vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: pageProps }),
  router: { post, get, on: () => () => undefined, visit: vi.fn() },
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}))
vi.mock("@/lib/http", () => ({ postJson, SERVER_CONTACT_EVENT: "edc:server-contact" }))

import QueryDraftsIndex from "@/pages/QueryDrafts/Index"

const detail = (overrides: Partial<DraftDetail> = {}): DraftDetail => ({
  id: 7,
  label: "D-7",
  number: "qdr_01JZ0000000000000000000000",
  subject_no: "11-001",
  site_code: "11",
  event: "スクリーニング",
  form: "バイタルサイン",
  item: "拡張期血圧",
  row: 1,
  item_oid: "DIABP",
  priority: "high",
  priority_label: "高",
  status: "pending",
  status_label: "承認待ち",
  text: "拡張期血圧の値をご確認ください。",
  check: null,
  age_days: 1,
  created_by: "DM 太郎",
  created_at: "2026-12-07T09:00:00+09:00",
  reject_reason: null,
  expire_reason: null,
  query_label: null,
  form_url: "/studies/1/subjects/2/events/3/forms/VS",
  entry_status: "in_progress",
  entry_status_label: "入力中（一時保存）",
  mcp_id: "qdr_01JZ0000000000000000000000",
  mcp_plan_id: "pln_01JZ0000000000000000000000",
  reason: "拡張期血圧と収縮期血圧の差が小さい。",
  text_ja: "拡張期血圧の値をご確認ください。",
  text_en: null,
  value: { state: "value", text: "80 mmHg" },
  evidence: [{ point: "11-001 ・ スクリーニング ・ バイタルサイン ・ 収縮期血圧", seen: "120", now: "125 mmHg", changed: true }],
  decided_by: null,
  decided_at: null,
  actions: ["approve", "reject"],
  urls: { approve: "/studies/1/query_drafts/7/approve", reject: "/studies/1/query_drafts/7/reject" },
  ...overrides,
})

const props: QueryDraftsIndexProps = {
  study: { id: 1, oid: "EX-001" },
  tabs: { active: "drafts", items: [{ key: "list", label: "クエリ一覧", url: "/studies/1/queries" }, { key: "drafts", label: "AI の下書き", url: "/studies/1/query_drafts", count: 1 }] },
  filters: { status: "pending" },
  options: { statuses: [{ value: "pending", label: "承認待ち" }] },
  list: { rows: [detail()], total: 1, page: 1, per_page: 50 },
  open_draft: null,
  urls: { index: "/studies/1/query_drafts", check_text: "/studies/1/queries/check_text" },
}

const fetchMock = vi.fn()
const renderPage = (p = props) => render(<MantineProvider env="test"><QueryDraftsIndex {...p} /></MantineProvider>)
const lastPost = () => post.mock.calls.at(-1) as [string, Record<string, unknown>]

async function openDraft() {
  renderPage()
  fireEvent.click(screen.getByTestId("draft-row-7"))
  await screen.findByTestId("draft-7")
  expect((fetchMock.mock.calls[0] as [string])[0]).toBe("/studies/1/query_drafts/7")
}

describe("AI の下書きの承認の画面", () => {
  beforeEach(() => {
    post.mockClear()
    postJson.mockReset()
    fetchMock.mockReset()
    fetchMock.mockResolvedValue({ ok: true, json: () => Promise.resolve({ draft: detail() }) } as unknown as Response)
    vi.stubGlobal("fetch", fetchMock)
  })
  afterEach(() => vi.unstubAllGlobals())

  it("行からパネルを読み、判断理由と根拠（変わった印）を出す。文面を直さなければそのまま承認する", async () => {
    await openDraft()
    // 対象のフォームが一時保存か入力完了かを、一覧と詳細に出す（2026-12-15 のユーザーの要望）
    expect(screen.getByTestId("draft-entry-status-7").textContent).toBe("入力中（一時保存）")
    expect(screen.getByTestId("draft-entry-status").textContent).toBe("入力中（一時保存）")
    expect(screen.getByTestId("draft-reason").textContent).toBe("拡張期血圧と収縮期血圧の差が小さい。")
    expect(screen.getByTestId("draft-evidence").textContent).toContain("queries.drafts.panel.changed")
    const open = screen.getByTestId("draft-open-form") // フォームは新しいタブで開く（2026-12-13 のユーザーの要望）
    expect(open.getAttribute("href")).toBe("/studies/1/subjects/2/events/3/forms/VS")
    expect(open.getAttribute("target")).toBe("_blank")
    expect(open.getAttribute("rel")).toBe("noopener noreferrer")
    fireEvent.click(screen.getByTestId("draft-approve"))
    expect(postJson).not.toHaveBeenCalled() // 直していなければ文面を確かめ直さない
    expect(lastPost()[0]).toBe("/studies/1/query_drafts/7/approve")
    expect(lastPost()[1]).toEqual({ text_ja: "拡張期血圧の値をご確認ください。", confirm_warnings: false, return_to: expect.stringMatching(/^\//) })
  })

  it("直した文面に警告があれば示し、確かめてから承認する", async () => {
    await openDraft()
    postJson.mockResolvedValueOnce({ warnings: [{ code: "day_in_text", message: "相対日（Day 8 など）が書かれています。" }] })
    fireEvent.change(screen.getByTestId("draft-text-ja"), { target: { value: "Day 1 の拡張期血圧をご確認ください。" } })
    expect(screen.getByTestId("draft-approve").textContent).toBe("queries.drafts.panel.approve_edited")
    fireEvent.click(screen.getByTestId("draft-approve"))
    expect(await screen.findByText("相対日（Day 8 など）が書かれています。")).toBeTruthy()
    expect(post).not.toHaveBeenCalled()
    fireEvent.click(screen.getByTestId("draft-approve-confirm"))
    expect(lastPost()[1]).toMatchObject({ text_ja: "Day 1 の拡張期血圧をご確認ください。", confirm_warnings: true })
  })

  it("却下は理由を書いてから", async () => {
    await openDraft()
    const reject = screen.getByTestId("draft-reject") as HTMLButtonElement
    expect(reject.disabled).toBe(true)
    fireEvent.change(screen.getByTestId("draft-reject-reason"), { target: { value: "原資料と一致している。" } })
    fireEvent.click(reject)
    await waitFor(() => expect(post).toHaveBeenCalledTimes(1))
    expect(lastPost()).toEqual(["/studies/1/query_drafts/7/reject", { reason: "原資料と一致している。", return_to: expect.stringMatching(/^\//) }, expect.anything()])
  })

  it("決定済みの下書きは操作の欄を出さず、出したクエリを示す", async () => {
    fetchMock.mockResolvedValue({
      ok: true,
      json: () => Promise.resolve({ draft: detail({ status: "approved", status_label: "承認", actions: [], query_label: "Q-12", decided_by: "DM 花子", decided_at: "2026-12-08T09:00:00+09:00" }) }),
    } as unknown as Response)
    renderPage()
    fireEvent.click(screen.getByTestId("draft-row-7"))
    await screen.findByTestId("draft-7")
    expect(screen.queryByTestId("draft-approve")).toBeNull()
    expect(screen.getByText("Q-12")).toBeTruthy()
  })
})
