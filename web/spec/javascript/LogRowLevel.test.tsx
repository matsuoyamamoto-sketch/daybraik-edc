// 行ごとの入力完了（DS-05 決定 12。log の Visit のフォーム）の入力画面（pages/Forms/Entry.tsx）を jsdom で描画する: 下のボタンを出さず、
// 行（1 事象）ごとに一時保存・入力完了・取り消し・削除を送る。1 行の保存の後もほかの行の未保存の入力を残す。行の状態のバッジと
// 「入力中の行」のしぼり込み。Inertia（router・usePage）はテストの代わりのものに置き換える
import { MantineProvider } from "@mantine/core"
import { DatesProvider } from "@mantine/dates"
import { ModalsProvider } from "@mantine/modals"
import { act, fireEvent, render, screen } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"
import type { FormEntryProps, ItemDef, StoredRow } from "@/types/data_capture"
import { formReview } from "./reviewFixtures"

const { post, pageProps } = vi.hoisted(() => ({
  post: vi.fn(),
  pageProps: { messages: {}, errors: {} as Record<string, string> },
}))
vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: pageProps }),
  router: { post, on: () => () => undefined, visit: vi.fn(), get: vi.fn() },
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}))
vi.mock("@/lib/http", () => ({ postJson: vi.fn(() => new Promise(() => undefined)), SERVER_CONTACT_EVENT: "edc:server-contact" }))

import FormEntry from "@/pages/Forms/Entry"

const term: ItemDef = {
  oid: "AETERM",
  label: "有害事象名",
  data_type: "text",
  required: true,
  control: "auto",
  unit: null,
  help: null,
  length: null,
  significant_digits: null,
  range: null,
  show_if: null,
  derivation: null,
  retired: false,
  choices: null,
}

// everCompleted: 一度でも入力完了にした行（取り消して入力中に戻した行を含む）。保存済みの値の変更と削除に理由が要る（DS-05 決定 13）
const stored = (rowNo: number, value: string, status: "complete" | "in_progress", everCompleted = status === "complete"): StoredRow => ({
  id: String(rowNo),
  row_no: rowNo,
  removed: false,
  remove_reason: null,
  entry_status: status,
  completed_at: status === "complete" ? "2026-12-15T01:00:00Z" : null,
  completed_by: status === "complete" ? "試験 花子" : null,
  reason_required: everCompleted,
  values: { AETERM: { value, state: "value", source: "entry", version: 1 } },
})

const props = (overrides: Partial<FormEntryProps> = {}): FormEntryProps => ({
  study: { id: 1, oid: "EX-001" },
  subject: { id: 2, subject_no: "11-001", status: "enrolled", site_code: "11", href: "/studies/1/subjects/2" },
  event: { id: 3, oid: "LOG", repeat_no: 1, name: "随時記録" },
  form: {
    oid: "AE",
    name: "有害事象",
    instructions: null,
    version: "u1",
    groups: [{ oid: "AE_MAIN", label: null, repeating: true, layout: "vertical", summary_items: ["AETERM"], items: [term] }],
  },
  form_instance: { id: 9, entry_status: "in_progress", lock_version: 4, completed_at: null, completed_by: null, version_id: 7 },
  row_level: true,
  rows: { AE_MAIN: [stored(1, "頭痛", "complete"), stored(2, "発熱", "in_progress")] },
  logic: { hidden: [], derived: {}, errors: {} },
  can_edit: true,
  checks: { warnings: [] },
  queries: null,
  review: formReview(),
  urls: { save: "/save", evaluate: "/evaluate", reopen: "/reopen", history: "/history" },
  ...overrides,
})

function renderPage(p: FormEntryProps) {
  return render(
    <MantineProvider env="test">
      <DatesProvider settings={{ locale: "ja" }}>
        <ModalsProvider>
          <FormEntry {...p} />
        </ModalsProvider>
      </DatesProvider>
    </MantineProvider>,
  )
}

type PostCall = [string, Record<string, unknown>, { preserveState?: unknown; onSuccess?: (page: { props: unknown }) => void }]
const lastPost = () => post.mock.calls[post.mock.calls.length - 1] as PostCall
const open = (id: string) => fireEvent.click(screen.getByTestId(`row-toggle-AE_MAIN-${id}`))
const input = (key: string) => screen.getByTestId(key) as HTMLInputElement

describe("行ごとの入力完了の入力画面（DS-05 決定 12）", () => {
  beforeEach(() => {
    post.mockClear()
    pageProps.errors = {}
  })

  it("下のボタンを出さず、行の状態のバッジと案内を出す。入力完了の行は取り消し、入力中の行は入力完了のボタン", () => {
    renderPage(props())
    expect(screen.queryByTestId("form-save")).toBeNull()
    expect(screen.queryByTestId("form-complete")).toBeNull()
    expect(screen.getByTestId("form-row-level")).toBeTruthy()
    expect(screen.getByTestId("row-status-AE_MAIN-1").textContent).toBe("form.rows.badge_complete")
    expect(screen.getByTestId("row-status-AE_MAIN-2").textContent).toBe("form.rows.badge_in_progress")
    open("1")
    open("2")
    expect(screen.getByTestId("row-completed-AE_MAIN-1").textContent).toBe("form.row_completed_by") // テストでは文言のキー
    expect(screen.queryByTestId("row-completed-AE_MAIN-2")).toBeNull()
    expect(screen.getByTestId("row-reopen-AE_MAIN-1")).toBeTruthy()
    expect(screen.queryByTestId("row-complete-AE_MAIN-1")).toBeNull()
    // 入力完了の行は「一時保存」を出さず、修正を入力完了のまま保存する「入力完了」（直すまで押せない。2026-12-15 のユーザーの決定）
    expect(screen.queryByTestId("row-save-AE_MAIN-1")).toBeNull()
    expect((screen.getByTestId("row-save-complete-AE_MAIN-1") as HTMLButtonElement).disabled).toBe(true)
    expect(screen.queryByTestId("row-save-complete-AE_MAIN-2")).toBeNull()
    expect(screen.queryByTestId("row-reopen-AE_MAIN-2")).toBeNull()
    expect(screen.getByTestId("row-complete-AE_MAIN-2")).toBeTruthy()
    expect((screen.getByTestId("row-save-AE_MAIN-2") as HTMLButtonElement).disabled).toBe(true)
  })

  it("一時保存はその行の値だけを送り、成功したらその行の未保存の入力だけを除いて、ほかの行の入力は残す", () => {
    const { rerender } = renderPage(props())
    open("1")
    open("2")
    fireEvent.change(input("AE_MAIN.1.AETERM"), { target: { value: "片頭痛" } })
    fireEvent.change(screen.getByTestId("AE_MAIN.1.AETERM-reason"), { target: { value: "転記の誤り" } })
    fireEvent.change(input("AE_MAIN.2.AETERM"), { target: { value: "高熱" } })
    expect(screen.queryByTestId("AE_MAIN.2.AETERM-reason")).toBeNull() // 一度も入力完了にしていない行は理由が要らない
    expect(screen.queryByTestId("row-reopen-AE_MAIN-1")).toBeNull() // 未保存の入力がある間は取り消せない

    fireEvent.click(screen.getByTestId("row-save-AE_MAIN-2"))
    const [url, body, opts] = lastPost()
    expect(url).toBe("/save")
    expect(body).toEqual({
      lock_version: 4,
      rows: { AE_MAIN: [{ row_no: 2, values: { AETERM: { value: "高熱", not_done: false, reason: "" } } }] },
      removals: [],
      complete: false,
      confirm_reopen: false,
      row: { group: "AE_MAIN", row_no: 2 },
    })
    expect(opts.preserveState).toBe(true)

    // サーバが読み直した行で描き直す（行 2 は保存済み）。行 1 の未保存の入力は残る
    const next = props({ rows: { AE_MAIN: [stored(1, "頭痛", "complete"), stored(2, "高熱", "in_progress")] } })
    act(() => {
      rerender(
        <MantineProvider env="test">
          <DatesProvider settings={{ locale: "ja" }}>
            <ModalsProvider>
              <FormEntry {...next} />
            </ModalsProvider>
          </DatesProvider>
        </MantineProvider>,
      )
      opts.onSuccess?.({ props: next })
    })
    expect(input("AE_MAIN.1.AETERM").value).toBe("片頭痛")
    expect(input("AE_MAIN.2.AETERM").value).toBe("高熱")
    expect((screen.getByTestId("row-save-AE_MAIN-2") as HTMLButtonElement).disabled).toBe(true)
    expect((screen.getByTestId("row-save-complete-AE_MAIN-1") as HTMLButtonElement).disabled).toBe(false)
  })

  it("新しい行は仮の名前で送り、保存の後はほかの新しい行を残す。入力完了はクエリになる警告があれば確かめる", () => {
    const warnings = [{ key: "AE_MAIN.2.AETERM", check: "EC.AE.001", message: "確認", query: null }]
    renderPage(props({ checks: { warnings } }))
    fireEvent.click(screen.getByRole("button", { name: "form.add_row" }))
    fireEvent.change(input("AE_MAIN.n1.AETERM"), { target: { value: "発疹" } })
    fireEvent.click(screen.getByTestId("row-complete-AE_MAIN-n1"))
    expect(lastPost()[1]).toMatchObject({ rows: { AE_MAIN: [{ key: "n1", values: { AETERM: { value: "発疹" } } }] }, complete: true,
                                          row: { group: "AE_MAIN", key: "n1" } })

    post.mockClear()
    open("2")
    fireEvent.click(screen.getByTestId("row-complete-AE_MAIN-2"))
    expect(post).not.toHaveBeenCalled()
    fireEvent.click(screen.getByTestId("form-complete-confirm"))
    expect(lastPost()[1]).toMatchObject({ rows: {}, complete: true, row: { group: "AE_MAIN", row_no: 2 } })
  })

  it("必須が空になる確認では、同じ行を入力中に戻して送り直す", () => {
    pageProps.errors = { form: "x", confirm_reopen: "true" }
    renderPage(props())
    open("1")
    fireEvent.change(input("AE_MAIN.1.AETERM"), { target: { value: "" } })
    fireEvent.change(screen.getByTestId("AE_MAIN.1.AETERM-reason"), { target: { value: "確認中" } })
    fireEvent.click(screen.getByTestId("row-save-complete-AE_MAIN-1"))
    expect(lastPost()[1]).toMatchObject({ confirm_reopen: false, complete: true, row: { group: "AE_MAIN", row_no: 1 } })
    fireEvent.click(screen.getByTestId("confirm-reopen-ok"))
    expect(lastPost()[1]).toMatchObject({ confirm_reopen: true, complete: true, row: { group: "AE_MAIN", row_no: 1 } })
  })

  it("取り消しは行ごとに理由を付けて送り、削除はすぐ送る（一度も入力完了にしていない行は理由なし）", () => {
    renderPage(props())
    open("1")
    fireEvent.click(screen.getByTestId("row-reopen-AE_MAIN-1"))
    fireEvent.change(screen.getByLabelText(/form.reopen_reason/), { target: { value: "SDV で誤りを確認" } })
    fireEvent.click(screen.getByTestId("reopen-submit"))
    expect(lastPost()[0]).toBe("/reopen")
    expect(lastPost()[1]).toEqual({ lock_version: 4, reason: "SDV で誤りを確認", row: { group: "AE_MAIN", row_no: 1 } })

    open("2")
    const removes = screen.getAllByRole("button", { name: "form.remove_row" })
    fireEvent.click(removes[1])
    expect(screen.queryByTestId("row-remove-reason")).toBeNull()
    expect(screen.getByTestId("row-remove-no-reason").textContent).toBe("form.remove_no_reason_body")
    fireEvent.click(screen.getByTestId("row-remove-submit"))
    expect(lastPost()[1]).toEqual({ lock_version: 4, rows: {}, removals: [{ group: "AE_MAIN", row_no: 2, reason: "" }] })

    // 入力完了にした行の削除は理由が要る
    fireEvent.click(removes[0])
    expect((screen.getByTestId("row-remove-submit") as HTMLButtonElement).disabled).toBe(true)
    fireEvent.change(screen.getByTestId("row-remove-reason"), { target: { value: "重複して登録" } })
    fireEvent.click(screen.getByTestId("row-remove-submit"))
    expect(lastPost()[1]).toEqual({ lock_version: 4, rows: {}, removals: [{ group: "AE_MAIN", row_no: 1, reason: "重複して登録" }] })
  })

  it("入力完了を取り消して入力中に戻した行は、変更に理由が要る。入力必須の項目の未実施は一時保存の行でも理由が要る", () => {
    renderPage(props({ rows: { AE_MAIN: [stored(1, "頭痛", "in_progress", true), stored(2, "悪心", "in_progress")] } }))
    open("1")
    open("2")
    fireEvent.change(input("AE_MAIN.1.AETERM"), { target: { value: "片頭痛" } })
    expect(screen.getByTestId("AE_MAIN.1.AETERM-reason")).toBeTruthy()
    fireEvent.click(screen.getByTestId("AE_MAIN.2.AETERM-not-done"))
    expect(screen.getByTestId("AE_MAIN.2.AETERM-reason")).toBeTruthy()
  })

  it("「入力中の行」でしぼる", () => {
    renderPage(props())
    fireEvent.click(screen.getByText("form.rows.in_progress"))
    expect(screen.queryByTestId("row-AE_MAIN-1")).toBeNull()
    expect(screen.getByTestId("row-AE_MAIN-2")).toBeTruthy()
  })
})
