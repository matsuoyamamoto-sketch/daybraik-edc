// フォーム入力の画面（pages/Forms/Entry.tsx）を jsdom で描画する: 表示条件で隠す項目、保存済みの値の変更で理由の欄、
// 未保存のときだけ保存できること、送る形、エディットチェックの警告と入力完了の確認（DS-06 9 章）。Inertia（router・usePage）はテストの代わりのものに置き換える
import { MantineProvider } from "@mantine/core"
import { DatesProvider } from "@mantine/dates"
import { ModalsProvider } from "@mantine/modals"
import { cleanup, fireEvent, render, screen } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"
import type { FormEntryProps } from "@/types/data_capture"
import { NavRailContext } from "@/layout/shell"
import { mockViewportWidth } from "./mediaWidth"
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

const choice = (code: string) => ({ code, label: code, retired: false })
const props = (overrides: Partial<FormEntryProps> = {}): FormEntryProps => ({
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
        ],
      },
      {
        oid: "IE_UNMET",
        label: "満たさなかった基準",
        repeating: true,
        layout: "table",
        items: [
          {
            oid: "IETESTCD",
            label: "基準",
            data_type: "single_choice",
            required: false,
            control: "dropdown",
            unit: null,
            help: null,
            length: null,
            significant_digits: null,
            range: null,
            show_if: "IE.IEYN == 'N'",
            derivation: null,
            retired: false,
            choices: [choice("IN01")],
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
  queries: null,
  review: formReview(),
  urls: { save: "/save", evaluate: "/evaluate", reopen: "/reopen", history: "/history" },
  ...overrides,
})

// rail: サイドバーをアイコンの列にたたんでいる（画面の枠が NavRailContext で渡す）
function renderPage(p: FormEntryProps, rail = false) {
  return render(
    <MantineProvider env="test">
      <DatesProvider settings={{ locale: "ja" }}>
        <ModalsProvider>
          <NavRailContext.Provider value={rail}>
            <FormEntry {...p} />
          </NavRailContext.Provider>
        </ModalsProvider>
      </DatesProvider>
    </MantineProvider>,
  )
}

describe("フォーム入力の画面", () => {
  beforeEach(() => {
    post.mockClear()
    pageProps.errors = {}
  })

  it("必須の「*」は項目名のすぐ後に続く（項目名を箱で囲むと、印が次の行に落ちる）", () => {
    renderPage(props())
    const mark = [...document.querySelectorAll(".mantine-InputWrapper-required")].find((el) => el.parentElement?.textContent?.startsWith("基準を満たす"))
    expect(mark?.previousSibling?.nodeType).toBe(Node.TEXT_NODE)
  })

  it("入力完了にしたことのあるフォームの保存済みの値を変えると理由の欄を出し、変えた値と理由だけを送る", () => {
    const p = props()
    renderPage({ ...p, rows: { IE_MAIN: [{ ...p.rows.IE_MAIN[0], reason_required: true }] } })
    const save = screen.getByTestId("form-save") as HTMLButtonElement
    expect(save.disabled).toBe(true)
    expect(screen.queryByTestId("IE_MAIN.1.IEYN-reason")).toBeNull()

    fireEvent.click(screen.getByRole("radio", { name: "N" }))
    const reason = screen.getByTestId("IE_MAIN.1.IEYN-reason")
    fireEvent.change(reason, { target: { value: "確認の誤り" } })
    expect(save.disabled).toBe(false)
    fireEvent.click(save)

    expect(post).toHaveBeenCalledTimes(1)
    const [url, body] = post.mock.calls[0] as [string, Record<string, unknown>]
    expect(url).toBe("/save")
    expect(body).toEqual({
      lock_version: 4,
      rows: { IE_MAIN: [{ row_no: 1, values: { IEYN: { value: "N", not_done: false, reason: "確認の誤り" } } }] },
      removals: [],
      complete: false,
      confirm_reopen: false,
    })
  })

  it("保存していない変更があると、下の帯の左に印を出す（段階 24-3）", () => {
    renderPage(props())
    expect(screen.queryByTestId("form-dirty")).toBeNull()
    fireEvent.click(screen.getByRole("radio", { name: "N" }))
    expect(screen.getByTestId("form-dirty").textContent).toBe("unsaved.title")
  })

  it("置いたままの説明（フォームの説明・閲覧だけの知らせ）は控えめなメモにし、色付きのお知らせ（role=alert）にしない（段階 24-3）", () => {
    const p = props()
    renderPage({ ...p, form: { ...p.form, instructions: "記入の注意" }, can_edit: false })
    expect(screen.getByText("記入の注意").closest('[role="alert"]')).toBeNull()
    expect(screen.getByText("form.read_only").closest('[role="alert"]')).toBeNull()
  })

  it("クエリの窓を開いている間は、本文が約 600px 残る幅（サイドバーを広げて 1400px 以上、たたんで 1200px 以上）だけ本文の右を窓の幅だけ空けて横に並べる（段階 24-3・24-4）", () => {
    vi.spyOn(globalThis, "fetch").mockImplementation(() => new Promise<Response>(() => undefined))
    const queries = (open: number | null): FormEntryProps["queries"] => ({
      markers: {}, form_instance_id: 9, can_raise: true, open_query: open, open_query_cell: null,
      urls: { threads: "/threads", raise: "/raise", check_text: "/check" },
    })
    const splitAt = (width: number, rail: boolean, open: number | null = 7) => {
      mockViewportWidth(width)
      renderPage(props({ queries: queries(open) }), rail)
      const el = document.querySelector<HTMLElement>("[data-query-split]")
      const style = el?.getAttribute("style") ?? ""
      cleanup()
      vi.restoreAllMocks()
      vi.spyOn(globalThis, "fetch").mockImplementation(() => new Promise<Response>(() => undefined))
      return el ? style : null
    }
    expect(splitAt(1440, false)).toContain("margin-right") // 広げて 1400px 以上
    expect(splitAt(1300, false)).toBeNull() // 広げて 1400px 未満は重ねる（本文が細くなりすぎる）
    expect(splitAt(1300, true)).toContain("margin-right") // たたんで 1200px 以上
    expect(splitAt(1100, true)).toBeNull()
    expect(splitAt(1440, false, null)).toBeNull() // 窓を開いていなければ空けない
    vi.restoreAllMocks()
  })

  it("一時保存の間（一度も入力完了にしていないフォーム）は、保存済みの値を変えても理由の欄を出さない（DS-05 決定 13）", () => {
    renderPage(props())
    fireEvent.click(screen.getByRole("radio", { name: "N" }))
    expect(screen.queryByTestId("IE_MAIN.1.IEYN-reason")).toBeNull()
    fireEvent.click(screen.getByTestId("form-save"))
    const [, body] = post.mock.calls[0] as [string, Record<string, unknown>]
    expect(body).toMatchObject({ rows: { IE_MAIN: [{ row_no: 1, values: { IEYN: { value: "N", not_done: false, reason: "" } } }] } })
  })

  it("入力完了のフォームは「一時保存」を出さず、修正を入力完了のまま保存する「入力完了」を出す（2026-12-15 のユーザーの決定）", () => {
    const p = props()
    renderPage({
      ...p,
      form_instance: { ...p.form_instance!, entry_status: "complete", completed_at: "2026-12-15T01:00:00Z", completed_by: "試験 花子" },
      rows: { IE_MAIN: [{ ...p.rows.IE_MAIN[0], reason_required: true }] },
    })
    expect(screen.queryByTestId("form-save")).toBeNull()
    expect(screen.queryByTestId("form-complete")).toBeNull()
    const save = screen.getByTestId("form-save-complete") as HTMLButtonElement
    expect(save.disabled).toBe(true)
    fireEvent.click(screen.getByRole("radio", { name: "N" }))
    fireEvent.change(screen.getByTestId("IE_MAIN.1.IEYN-reason"), { target: { value: "確認の誤り" } })
    expect(save.disabled).toBe(false)
    fireEvent.click(save)
    const [, body] = post.mock.calls[0] as [string, Record<string, unknown>]
    expect(body).toMatchObject({ complete: true, confirm_reopen: false, rows: { IE_MAIN: [{ row_no: 1, values: { IEYN: { value: "N", reason: "確認の誤り" } } }] } })
  })

  it("表示条件で隠れた項目は出さず、新しい行は仮の名前で足す", () => {
    renderPage(props({ logic: { hidden: ["IE_UNMET.n1.IETESTCD"], derived: {}, errors: {} } }))
    fireEvent.click(screen.getByRole("button", { name: "form.add_row" }))
    expect(screen.getByTestId("row-IE_UNMET-n1")).toBeTruthy()
    expect(screen.queryByTestId("IE_UNMET.n1.IETESTCD")).toBeNull()
  })

  it("表型（layout: table）のグループも項目を縦に並べる（2026-12-13 のユーザーの決定。列に並べると入力欄とラベルが重なる）", () => {
    const base = props()
    const [main, unmet] = base.form.groups
    const note = {
      ...unmet.items[0],
      oid: "IENOTE",
      label: "メモ",
      data_type: "text" as const,
      control: "auto" as const,
      show_if: null,
      choices: null,
    }
    const { container } = renderPage(props({ form: { ...base.form, groups: [main, { ...unmet, items: [unmet.items[0], note] }] } }))
    fireEvent.click(screen.getByRole("button", { name: "form.add_row" }))
    expect(screen.getByTestId("IE_UNMET.n1.IENOTE")).toBeTruthy()
    expect(container.ownerDocument.querySelector(".mantine-SimpleGrid-root")).toBeNull()
  })

  it("サーバの誤りは項目の直下に、他の人の保存は開き直しを示す", () => {
    pageProps.errors = { "IE_MAIN.1.IEYN": "選択肢にない値です。", form: "入力に誤りがあります（1 件）。", stale: "true" }
    renderPage(props())
    expect(screen.getByTestId("IE_MAIN.1.IEYN-error").textContent).toContain("選択肢にない値です。")
    expect(screen.getByTestId("form-stale")).toBeTruthy()
    expect(screen.queryByTestId("form-error")).toBeNull()
  })

  it("エディットチェックの警告を項目の下に出し、クエリになるものがあれば入力完了の前に件数を確かめる", () => {
    const warnings = [
      { key: "IE_MAIN.1.IEYN", check: "EC.IE.001", message: "基準を確かめてください", query: null },
      { key: "IE_MAIN.1.IEYN", check: "EC.IE.002", message: "回答済みの確認", query: "answered" as const },
    ]
    renderPage(props({ checks: { warnings } }))
    const shown = screen.getAllByTestId("IE_MAIN.1.IEYN-check").map((e) => e.textContent)
    expect(shown).toEqual(["基準を確かめてくださいEC.IE.001", "回答済みの確認EC.IE.002form.check_query_answered"])

    fireEvent.click(screen.getByTestId("form-complete"))
    expect(post).not.toHaveBeenCalled()
    fireEvent.click(screen.getByTestId("form-complete-confirm"))
    expect(post).toHaveBeenCalledTimes(1)
    expect((post.mock.calls[0] as [string, Record<string, unknown>])[1]).toMatchObject({ complete: true })
  })

  it("クエリになる警告がなければ確かめずに入力完了にする", () => {
    renderPage(props({ checks: { warnings: [{ key: "IE_MAIN.1.IEYN", check: "EC.IE.001", message: "確認", query: "open" }] } }))
    fireEvent.click(screen.getByTestId("form-complete"))
    expect(post).toHaveBeenCalledTimes(1)
  })

  it("同じ Visit の次のフォームへのリンクを「症例に戻る」の右に出し、最後のフォームでは出さない（2026-12-13）", () => {
    const { unmount } = renderPage(props({ next_form: { oid: "VS", name: "バイタルサイン", href: "/studies/1/subjects/2/events/3/forms/VS" } }))
    const next = screen.getByTestId("form-next")
    expect(next.getAttribute("href")).toBe("/studies/1/subjects/2/events/3/forms/VS")
    expect(next.textContent).toContain("form.next")
    unmount()
    renderPage(props({ next_form: null }))
    expect(screen.queryByTestId("form-next")).toBeNull()
  })

  it("自動計算の項目は使えない欄（薄い字）にせず、読むだけの欄にして値を濃く出す（2026-12-13）", () => {
    const base = props()
    const age = { ...base.form.groups[0].items[0], oid: "AGE", label: "年齢", data_type: "integer" as const, control: "text", required: false,
                  derivation: "age(DM.BRTHDAT, IC.DSSTDAT)", choices: [] }
    const p = props({
      form: { ...base.form, groups: [{ ...base.form.groups[0], items: [...base.form.groups[0].items, age] }, base.form.groups[1]] },
      rows: { IE_MAIN: [{ ...base.rows.IE_MAIN[0], values: { ...base.rows.IE_MAIN[0].values, AGE: { value: "66", state: "value", source: "system", version: 1 } } }] },
    })
    for (const canEdit of [true, false]) {
      const { unmount } = renderPage({ ...p, can_edit: canEdit })
      const input = screen.getByDisplayValue("66") as HTMLInputElement
      expect(input.disabled).toBe(false)
      expect(input.readOnly).toBe(true)
      expect(input.getAttribute("data-derived")).toBe("true") // 見た目は styles/app.css（実ブラウザのテストで確かめる）
      unmount()
    }
  })

  it("入力の権限がなければ保存のボタンを出さない。閲覧は使えない欄（薄い字）にせず、読むだけの欄で値を濃く出す（2026-12-13）", () => {
    const base = props()
    const term = { ...base.form.groups[0].items[0], oid: "IETERM", label: "メモ", data_type: "text" as const, control: "text", required: false, choices: [] }
    const memo = { ...term, oid: "IEMEMO", label: "備考" }
    renderPage(
      props({
        can_edit: false,
        form: { ...base.form, groups: [{ ...base.form.groups[0], items: [...base.form.groups[0].items, term, memo] }, base.form.groups[1]] },
        rows: {
          IE_MAIN: [
            {
              ...base.rows.IE_MAIN[0],
              values: {
                ...base.rows.IE_MAIN[0].values,
                IETERM: { value: "基準 3 を確認", state: "value", source: "entry", version: 1 },
                IEMEMO: { value: null, state: "not_done", source: "entry", version: 1 },
              },
            },
          ],
        },
      }),
    )
    expect(screen.queryByTestId("form-save")).toBeNull()
    const text = screen.getByDisplayValue("基準 3 を確認") as HTMLInputElement
    expect(text.disabled).toBe(false)
    expect(text.readOnly).toBe(true)
    expect(text.getAttribute("data-readonly")).toBe("true")
    // ラジオは使えなくせず（選んだものがふつうの色で見える）、押しても変わらない
    const yes = screen.getByRole("radio", { name: "Y" }) as HTMLInputElement
    const no = screen.getByRole("radio", { name: "N" }) as HTMLInputElement
    expect([yes.disabled, no.disabled, yes.checked]).toEqual([false, false, true])
    fireEvent.click(no)
    expect([yes.checked, no.checked]).toEqual([true, false])
    expect(screen.queryByRole("button", { name: "common.reset" })).toBeNull()
    // 未実施は印で示す（未実施のチェックは閲覧では出さない）
    expect(screen.getByTestId("IE_MAIN.1.IEMEMO-not-done-badge").textContent).toBe("form.not_done")
    expect(screen.queryByTestId("IE_MAIN.1.IEMEMO-not-done")).toBeNull()
  })
})
