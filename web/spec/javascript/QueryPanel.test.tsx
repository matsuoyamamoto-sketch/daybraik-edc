// クエリの画面（DS-07 11 章）を jsdom で描画する: フォームの項目の印（件数・発行のボタン）、やりとりのパネル（JSON で読み、
// 選んだ操作と文面を送る）、手動クエリの発行（文面の警告を確かめてから出す）、クエリ一覧の行からパネルを開くこと。
// Inertia（router・usePage）・fetch・postJson はテストの代わりのものに置き換える
import { MantineProvider } from "@mantine/core"
import { DatesProvider } from "@mantine/dates"
import { ModalsProvider } from "@mantine/modals"
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react"
import type { ReactNode } from "react"
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"
import type { FormEntryProps } from "@/types/data_capture"
import { mockViewportWidth } from "./mediaWidth"
import { formReview } from "./reviewFixtures"
import type { QueriesIndexProps, QueryThread } from "@/types/queries"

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

import FormEntry from "@/pages/Forms/Entry"
import QueriesIndex from "@/pages/Queries/Index"

const thread = (overrides: Partial<QueryThread> = {}): QueryThread => ({
  id: 5,
  label: "Q-5",
  number: "qry_01JZ0000000000000000000000",
  subject_no: "11-001",
  site_code: "11",
  event: "スクリーニング",
  form: "適格性確認",
  item: "基準を満たす",
  event_oid: "SCR",
  form_oid: "IE",
  group: "IE_MAIN",
  row: 1,
  item_oid: "IEYN",
  origin: "dm",
  origin_label: "DM",
  status: "answered",
  status_label: "回答済み",
  text: "原資料をご確認ください。",
  check: null,
  age_days: 2,
  raised_at: "2026-12-06T09:00:00+09:00",
  answered_at: "2026-12-07T09:00:00+09:00",
  closed_at: null,
  form_url: "/studies/1/subjects/2/events/3/forms/IE?query=5",
  mcp_id: "qry_01JZ0000000000000000000000",
  answer_count: 1,
  reopen_count: 0,
  deviation: false,
  outcome: null,
  value: { state: "value", text: "Y" },
  messages: [
    { kind: "raise", label: "発行", body: "原資料をご確認ください。", author: "DM 太郎", system: false, at: "2026-12-06T09:00:00+09:00" },
    { kind: "answer", label: "回答", body: "確認しました。", author: "CRC 花子", system: false, at: "2026-12-07T09:00:00+09:00" },
  ],
  actions: ["requery", "resolve", "cancel"],
  urls: { respond: "/studies/1/queries/5/respond" },
  ...overrides,
})

const fetchMock = vi.fn()
const respondWith = (threads: QueryThread[]) =>
  fetchMock.mockResolvedValue({ ok: true, json: () => Promise.resolve({ threads }) } as unknown as Response)

const choice = (code: string) => ({ code, label: code, retired: false })
const entryProps = (queries: FormEntryProps["queries"]): FormEntryProps => ({
  study: { id: 1, oid: "EX-001" },
  subject: { id: 2, subject_no: "11-001", status: "screening", site_code: "11", href: "/studies/1/subjects/2" },
  event: { id: 3, oid: "SCR", repeat_no: 1, name: "スクリーニング" },
  form: {
    oid: "IE",
    name: "適格性確認",
    instructions: null,
    version: "u1",
    groups: [
      {
        oid: "IE_MAIN",
        label: null,
        repeating: false,
        layout: "vertical",
        items: [
          {
            oid: "IEYN",
            label: "基準を満たす",
            data_type: "single_choice",
            required: true,
            control: "radio",
            unit: null,
            help: null,
            length: null,
            significant_digits: null,
            range: null,
            show_if: null,
            derivation: null,
            retired: false,
            choices: [choice("Y"), choice("N")],
          },
          {
            oid: "IENOTE",
            label: "メモ",
            data_type: "text",
            required: false,
            control: "text",
            unit: null,
            help: null,
            length: 200,
            significant_digits: null,
            range: null,
            show_if: null,
            derivation: null,
            retired: false,
            choices: [],
          },
        ],
      },
    ],
  },
  form_instance: { id: 9, entry_status: "in_progress", lock_version: 4, completed_at: null, completed_by: null, version_id: 7 },
  rows: {
    IE_MAIN: [
      {
        id: "1",
        row_no: 1,
        removed: false,
        remove_reason: null,
        values: { IEYN: { value: "Y", state: "value", source: "entry", version: 1 } },
      },
    ],
  },
  logic: { hidden: [], derived: {}, errors: {} },
  can_edit: true,
  checks: { warnings: [] },
  queries,
  review: formReview(),
  urls: { save: "/save", evaluate: "/evaluate", reopen: "/reopen", history: "/history" },
})

const formQueries = (overrides: Partial<NonNullable<FormEntryProps["queries"]>> = {}): FormEntryProps["queries"] => ({
  markers: { "IE_MAIN.1.IEYN": { open: 0, answered: 1, closed: 2 } },
  form_instance_id: 9,
  can_raise: true,
  open_query: null,
  open_query_cell: null,
  urls: { threads: "/studies/1/queries/threads", raise: "/studies/1/queries", check_text: "/studies/1/queries/check_text" },
  ...overrides,
})

function renderWith(node: ReactNode) {
  return render(
    <MantineProvider env="test">
      <DatesProvider settings={{ locale: "ja" }}>
        <ModalsProvider>{node}</ModalsProvider>
      </DatesProvider>
    </MantineProvider>,
  )
}

const lastPost = () => post.mock.calls.at(-1) as [string, Record<string, unknown>]

describe("クエリの画面", () => {
  beforeEach(() => {
    post.mockClear()
    get.mockClear()
    postJson.mockReset()
    fetchMock.mockReset()
    vi.stubGlobal("fetch", fetchMock)
  })
  afterEach(() => vi.unstubAllGlobals())

  it("項目の印は未解決の件数を出し、押すとその項目のクエリをパネルに読む", async () => {
    respondWith([thread()])
    renderWith(<FormEntry {...entryProps(formQueries())} />)
    const marker = screen.getByTestId("IE_MAIN.1.IEYN-queries")
    expect(marker.textContent).toBe("1") // 回答済み 1（閉じた 2 は数えない）
    fireEvent.click(marker)

    expect(await screen.findByTestId("query-5")).toBeTruthy()
    const [url] = fetchMock.mock.calls[0] as [string]
    expect(url).toBe("/studies/1/queries/threads?form_instance_id=9&group=IE_MAIN&row=1&item=IEYN")
    expect(screen.getByText("確認しました。")).toBeTruthy()
    expect(screen.getByText(/qry_01JZ0000000000000000000000/)).toBeTruthy() // MCP の ID（決定 11）
  })

  it("クエリのない保存済みの項目は、発行できるときだけ「クエリを出す」を出す。クエリを読めなければ印を出さない", () => {
    const { unmount } = renderWith(<FormEntry {...entryProps(formQueries({ markers: {} }))} />)
    expect(screen.getByTestId("IE_MAIN.1.IENOTE-queries")).toBeTruthy()
    unmount()
    renderWith(<FormEntry {...entryProps(formQueries({ markers: {}, can_raise: false }))} />)
    expect(screen.queryByTestId("IE_MAIN.1.IENOTE-queries")).toBeNull()
    renderWith(<FormEntry {...entryProps(null)} />)
    expect(screen.queryByTestId("IE_MAIN.1.IEYN-queries")).toBeNull()
  })

  it("パネルで選んだ操作と文面を送り、送った画面へ戻す", async () => {
    respondWith([thread()])
    renderWith(<FormEntry {...entryProps(formQueries({ open_query: 5 }))} />) // 一覧の「フォームを開く」から来た
    await screen.findByTestId("query-5")
    expect((fetchMock.mock.calls[0] as [string])[0]).toBe("/studies/1/queries/threads?id=5")

    const submit = screen.getByTestId("query-5-submit") as HTMLButtonElement
    expect(submit.disabled).toBe(true) // 文面がない
    fireEvent.click(screen.getByRole("radio", { name: "queries.panel.actions.resolve" }))
    fireEvent.change(screen.getByTestId("query-5-body"), { target: { value: "確認しました。閉じます。" } })
    fireEvent.click(submit)

    const [url, body] = lastPost()
    expect(url).toBe("/studies/1/queries/5/respond")
    expect(body).toEqual({ kind: "resolve", body: "確認しました。閉じます。", return_to: expect.stringMatching(/^\//) })
  })

  it("手動クエリの文面に警告があれば示し、確かめてから出す。警告がなければそのまま出す", async () => {
    respondWith([])
    renderWith(<FormEntry {...entryProps(formQueries({ markers: {} }))} />)
    fireEvent.click(screen.getByTestId("IE_MAIN.1.IEYN-queries"))
    await screen.findByText("queries.panel.none")

    postJson.mockResolvedValueOnce({ warnings: [{ code: "day_in_text", message: "相対日（Day 8 など）が書かれています。" }] })
    fireEvent.change(screen.getByTestId("query-new-text"), { target: { value: "Day 8 の値をご確認ください。" } })
    fireEvent.click(screen.getByTestId("query-raise"))
    expect(await screen.findByText("相対日（Day 8 など）が書かれています。")).toBeTruthy()
    expect(postJson).toHaveBeenCalledWith("/studies/1/queries/check_text", { text: "Day 8 の値をご確認ください。" })
    expect(post).not.toHaveBeenCalled()
    fireEvent.click(screen.getByTestId("query-raise-confirm"))
    expect(lastPost()).toEqual([
      "/studies/1/queries",
      {
        form_instance_id: 9,
        group: "IE_MAIN",
        row: 1,
        item: "IEYN",
        text: "Day 8 の値をご確認ください。",
        confirm_warnings: true,
        return_to: expect.stringMatching(/^\//),
      },
      expect.anything(),
    ])

    // 文面を直すと警告を消し、確かめ直す
    postJson.mockResolvedValueOnce({ warnings: [] })
    fireEvent.change(screen.getByTestId("query-new-text"), { target: { value: "値をご確認ください。" } })
    expect(screen.queryByTestId("query-raise-confirm")).toBeNull()
    fireEvent.click(screen.getByTestId("query-raise"))
    await waitFor(() => expect(post).toHaveBeenCalledTimes(2))
    expect(lastPost()[1]).toMatchObject({ text: "値をご確認ください。", confirm_warnings: false })
  })

  const indexProps = (filters: QueriesIndexProps["filters"] = { status: "open" }): QueriesIndexProps => ({
    study: { id: 1, oid: "EX-001" },
    tabs: { active: "list", items: [{ key: "list", label: "クエリ一覧", url: "/studies/1/queries" }] },
    filters,
    options: { statuses: [{ value: "open", label: "未回答" }], sites: [], origins: [{ value: "monitor", label: "モニター" }], forms: [] },
    list: { rows: [thread({ status: "open", status_label: "未回答" })], total: 1, page: 1, per_page: 50 },
    open_query: null,
    urls: { index: "/studies/1/queries", csv: "/studies/1/queries.csv", threads: "/studies/1/queries/threads" },
  })

  it("一覧の行を選ぶと、そのクエリをパネルに読み、フォームを新しいタブで開くリンクを出す", async () => {
    respondWith([thread({ status: "open", status_label: "未回答", actions: [] })])
    renderWith(<QueriesIndex {...indexProps()} />)
    fireEvent.click(screen.getByTestId("query-row-5"))
    const card = await screen.findByTestId("query-5")
    expect((fetchMock.mock.calls[0] as [string])[0]).toBe("/studies/1/queries/threads?id=5")
    const open = card.querySelector("[data-testid=\"query-5-open-form\"]")!
    expect(open.getAttribute("href")).toBe("/studies/1/subjects/2/events/3/forms/IE?query=5")
    expect(open.getAttribute("target")).toBe("_blank") // 一覧と選んだクエリを残す（2026-12-13 のユーザーの要望）
    expect(open.getAttribute("rel")).toBe("noopener noreferrer")
    expect(screen.queryByTestId("query-5-submit")).toBeNull() // 操作できないときは送る欄を出さない
  })

  it("一覧の絞り込みは状態・施設・症例番号を 1 行に、発行元・フォーム・経過日数は「詳細な絞り込み」でたたむ。そのどれかで絞っていれば開いておき、入れた数を出す（段階 24-4）", () => {
    renderWith(<QueriesIndex {...indexProps()} />)
    const toggle = screen.getByTestId("queries-more-toggle")
    const more = screen.getByTestId("queries-more-filters")
    expect(toggle.getAttribute("aria-expanded")).toBe("false")
    expect(more.getAttribute("aria-hidden")).toBe("true")
    expect(more.textContent).toContain("queries.index.origin")
    expect(more.textContent).toContain("queries.index.min_age")
    expect(more.textContent).not.toContain("queries.index.subject")
    expect(screen.queryByTestId("queries-more-count")).toBeNull()
    fireEvent.click(toggle)
    expect(toggle.getAttribute("aria-expanded")).toBe("true")
    expect(more.getAttribute("aria-hidden")).toBe("false")
    cleanup()

    renderWith(<QueriesIndex {...indexProps({ status: "open", origin: "monitor", min_age: "7" })} />)
    expect(screen.getByTestId("queries-more-toggle").getAttribute("aria-expanded")).toBe("true")
    expect(screen.getByTestId("queries-more-filters").getAttribute("aria-hidden")).toBe("false")
    expect(screen.getByTestId("queries-more-count").textContent).toBe("2")
  })

  it("状態のほかで絞っていれば、絞り込みの行にも「絞り込みを解除」を出し、初めの絞り込みに戻す。番号の列は横に送っても止める（段階 24-5）", () => {
    renderWith(<QueriesIndex {...indexProps()} />)
    expect(screen.queryByTestId("queries-clear-inline")).toBeNull() // 状態だけなら出さない
    expect(screen.getByTestId("queries").classList.contains("edc-sticky-first")).toBe(true)
    cleanup()

    renderWith(<QueriesIndex {...indexProps({ status: "open", subject: "11-" })} />)
    fireEvent.click(screen.getByTestId("queries-clear-inline"))
    expect(get).toHaveBeenLastCalledWith("/studies/1/queries")
  })

  it("パネルはヘッダーの下から開き、開いている間は入力画面と同じ幅の条件で一覧を左に寄せて横に並べる（段階 24-4）", async () => {
    respondWith([thread({ status: "open", status_label: "未回答", actions: [] })])
    mockViewportWidth(1440)
    renderWith(<QueriesIndex {...indexProps()} />)
    const split = () => document.querySelector<HTMLElement>("[data-query-split]")
    expect(split()).toBeNull()
    fireEvent.click(screen.getByTestId("query-row-5"))
    await screen.findByTestId("query-5")
    expect(split()?.getAttribute("style")).toContain("margin-right")
    expect(document.querySelector<HTMLElement>(".mantine-Drawer-inner")?.style.top).toBe("56px")
    cleanup()
    vi.restoreAllMocks()

    respondWith([thread({ status: "open", status_label: "未回答", actions: [] })])
    mockViewportWidth(1300) // サイドバーを広げて 1400px 未満は重ねる
    renderWith(<QueriesIndex {...indexProps()} />)
    fireEvent.click(screen.getByTestId("query-row-5"))
    await screen.findByTestId("query-5")
    expect(split()).toBeNull()
    vi.restoreAllMocks()
  })
})
