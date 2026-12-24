// ログ形式（繰り返しグループ）の行のしぼり込みとたたみ（components/form/LogRows.tsx。DS-05 13 章、2026-12-13 のユーザーの選択）を
// フォーム入力の画面で jsdom に描画する: 保存済みの行はたたんで spec の summary_items の要約を出し、新しい行は開く。帯で
// クエリのある行（終わっていないもの）・誤りや警告のある行・未入力の必須項目のある行・文字でしぼり、保存していない入力のある行は隠さない。クエリの一覧から来たら
// その行を開いて項目を目立たせる。あわせて、1 つだけ選ぶ項目の control: checkbox（1 番目の選択肢を「チェック = その値」）
import { MantineProvider } from "@mantine/core"
import { DatesProvider } from "@mantine/dates"
import { ModalsProvider } from "@mantine/modals"
import { act, fireEvent, render, screen } from "@testing-library/react"
import type { ReactNode } from "react"
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"
import type { FormEntryProps, ItemDef, StoredRow } from "@/types/data_capture"
import { formReview } from "./reviewFixtures"

const { pageProps } = vi.hoisted(() => ({ pageProps: { messages: { form: { rows: { summary_sep: " ｜ " } } }, errors: {} as Record<string, string> } }))
vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: pageProps }),
  router: { post: vi.fn(), on: () => () => undefined, visit: vi.fn(), get: vi.fn() },
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}))
vi.mock("@/lib/http", () => ({ postJson: vi.fn(() => new Promise(() => undefined)), SERVER_CONTACT_EVENT: "edc:server-contact" }))

import FormEntry from "@/pages/Forms/Entry"

const item = (over: Partial<ItemDef>): ItemDef => ({
  oid: "X",
  label: "X",
  data_type: "text",
  required: false,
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
  ...over,
})
const grades = [1, 2, 3].map((n) => ({ code: String(n), label: `Grade ${n}`, retired: false }))
const ny = [
  { code: "Y", label: "はい", retired: false },
  { code: "N", label: "いいえ", retired: false },
]
const cell = (value: string) => ({ value, state: "value" as const, source: "entry", version: 1 })
const aeRow = (n: number, term: string, grade: string, ongoing = ""): StoredRow => ({
  id: String(n),
  row_no: n,
  removed: false,
  remove_reason: null,
  values: { AETERM: cell(term), AESTDAT: cell(`2026-11-0${n}`), AEGR: cell(grade), ...(ongoing ? { AEONGO: cell(ongoing) } : {}) },
})

const props = (overrides: Partial<FormEntryProps> = {}, summary: string[] | null = ["AETERM", "AEGR"]): FormEntryProps => ({
  study: { id: 1, oid: "EX-001" },
  subject: { id: 2, subject_no: "11-001", status: "enrolled", site_code: "11", href: "/studies/1/subjects/2" },
  event: { id: 3, oid: "AE", repeat_no: 1, name: "有害事象" },
  form: {
    oid: "AE",
    name: "有害事象",
    instructions: null,
    version: "r2",
    groups: [
      {
        oid: "AE_MAIN",
        label: "有害事象",
        repeating: true,
        layout: "table",
        summary_items: summary,
        items: [
          item({ oid: "AETERM", label: "事象名", required: true }),
          item({ oid: "AESTDAT", label: "発現日", data_type: "date" }),
          item({ oid: "AEONGO", label: "継続", data_type: "single_choice", control: "checkbox", choices: ny }),
          item({ oid: "AEGR", label: "Grade", data_type: "single_choice", control: "dropdown", choices: grades }),
        ],
      },
    ],
  },
  form_instance: { id: 9, entry_status: "in_progress", lock_version: 4, completed_at: null, completed_by: null, version_id: 7 },
  rows: { AE_MAIN: [aeRow(1, "発熱", "2"), aeRow(2, "悪心", "1"), aeRow(3, "頭痛", "3", "N")] },
  logic: { hidden: [], derived: {}, errors: {} },
  can_edit: true,
  checks: { warnings: [{ key: "AE_MAIN.2.AEGR", check: "EC.AE.009", message: "Grade を確かめてください。", query: null }] },
  queries: {
    markers: {
      "AE_MAIN.1.AETERM": { open: 1, answered: 0, closed: 0 },
      "AE_MAIN.3.AEGR": { open: 0, answered: 0, closed: 2 }, // 終わったクエリだけの行は「クエリのある行」に入れない
    },
    form_instance_id: 9,
    can_raise: true,
    open_query: null,
    open_query_cell: null,
    urls: { threads: "/threads", raise: "/raise", check_text: "/check" },
  },
  review: formReview(),
  urls: { save: "/save", evaluate: "/evaluate", reopen: "/reopen", history: "/history" },
  ...overrides,
})

const renderPage = (p: FormEntryProps) =>
  render(
    <MantineProvider env="test">
      <DatesProvider settings={{ locale: "ja" }}>
        <ModalsProvider>
          <FormEntry {...p} />
        </ModalsProvider>
      </DatesProvider>
    </MantineProvider>,
  )
const shownRows = () =>
  screen.queryAllByTestId(/^row-AE_MAIN-[^-]+$/).map((el) => el.getAttribute("data-testid")!.replace("row-AE_MAIN-", ""))
const filterTo = (label: RegExp) => act(() => fireEvent.click(screen.getByText(label)))

beforeEach(() => {
  pageProps.errors = {}
})
afterEach(() => vi.restoreAllMocks())

describe("ログ形式の行のしぼり込みとたたみ", () => {
  it("保存済みの行はたたんで spec の要約の項目と印を出し、押すと開く。新しい行は開いて出す", () => {
    renderPage(props())
    expect(shownRows()).toEqual(["1", "2", "3"])
    expect(screen.getByTestId("row-summary-AE_MAIN-1").textContent).toBe("発熱 ｜ Grade 2")
    expect(screen.queryByTestId("AE_MAIN.1.AETERM")).toBeNull() // たたんでいる
    expect(screen.getByTestId("row-queries-AE_MAIN-1").textContent).toBe("form.rows.badge_queries")
    expect(screen.queryByTestId("row-queries-AE_MAIN-3")).toBeNull()
    expect(screen.getByTestId("row-problems-AE_MAIN-2")).toBeTruthy() // チェックに合わない値
    expect(screen.queryByTestId("row-missing-AE_MAIN-2")).toBeNull()
    act(() => fireEvent.click(screen.getByTestId("row-toggle-AE_MAIN-1")))
    expect(screen.getByTestId("AE_MAIN.1.AETERM")).toBeTruthy()
    act(() => fireEvent.click(screen.getByText("form.add_row")))
    expect(screen.getByTestId("AE_MAIN.n1.AETERM")).toBeTruthy()
    act(() => fireEvent.click(screen.getByTestId("rows-collapse-AE_MAIN")))
    expect(screen.queryByTestId("AE_MAIN.n1.AETERM")).toBeNull()
    act(() => fireEvent.click(screen.getByTestId("rows-expand-AE_MAIN")))
    expect(screen.getByTestId("AE_MAIN.3.AETERM")).toBeTruthy()
  })

  it("要約の項目の指定がなければ、使用終了でない初めの 3 項目を出す（未入力は —）", () => {
    const p = props({}, null)
    const g = p.form.groups[0]
    const retired = { ...g.items[1], oid: "AEOLD", label: "旧項目", retired: true }
    renderPage({ ...p, form: { ...p.form, groups: [{ ...g, items: [g.items[0], retired, ...g.items.slice(1)] }] } })
    expect(screen.getByTestId("row-summary-AE_MAIN-3").textContent).toBe("頭痛 ｜ 2026-11-03 ｜ いいえ")
    expect(screen.getByTestId("row-summary-AE_MAIN-1").textContent).toBe("発熱 ｜ 2026-11-01 ｜ —")
  })

  it("クエリのある行・誤りや警告のある行・未入力のある行・文字でしぼる。保存していない入力のある行も隠し、隠れた数を出す", () => {
    renderPage(props())
    filterTo(/^form\.rows\.queries/)
    expect(shownRows()).toEqual(["1"])
    expect(screen.getByTestId("rows-count-AE_MAIN")).toBeTruthy()
    filterTo(/^form\.rows\.problems/)
    expect(shownRows()).toEqual(["2"])
    filterTo(/^form\.rows\.all/)
    // 保存していない入力のある行も、条件に合わなければ隠し、隠れた数を帯に出す（2026-12-15 のユーザーの選択）
    act(() => fireEvent.click(screen.getByTestId("row-toggle-AE_MAIN-3")))
    fireEvent.change(screen.getByTestId("AE_MAIN.3.AETERM"), { target: { value: "頭痛（軽度）" } })
    expect(screen.queryByTestId("rows-hidden-unsaved-AE_MAIN")).toBeNull()
    filterTo(/^form\.rows\.queries/)
    expect(shownRows()).toEqual(["1"])
    expect(screen.getByTestId("rows-hidden-unsaved-AE_MAIN").textContent).toBe("form.rows.hidden_unsaved")
    filterTo(/^form\.rows\.all/)
    fireEvent.change(screen.getByTestId("AE_MAIN.3.AETERM"), { target: { value: "頭痛" } }) // 元に戻すと数から外れる
    filterTo(/^form\.rows\.queries/)
    expect(screen.queryByTestId("rows-hidden-unsaved-AE_MAIN")).toBeNull()
    filterTo(/^form\.rows\.all/)
    fireEvent.change(screen.getByTestId("rows-search-AE_MAIN"), { target: { value: "grade 3" } }) // 選択肢はラベルで探す
    expect(shownRows()).toEqual(["3"])
    fireEvent.change(screen.getByTestId("rows-search-AE_MAIN"), { target: { value: "めまい" } })
    expect(screen.getByTestId("rows-none-AE_MAIN")).toBeTruthy()
    act(() => fireEvent.click(screen.getByText("form.add_row")))
    // 行を足すと、足した行が見えるようにしぼり込みと文字を外す
    expect(shownRows()).toEqual(["1", "2", "3", "n1"])
    expect((screen.getByTestId("rows-search-AE_MAIN") as HTMLInputElement).value).toBe("")
    // 未入力の必須項目（事象名）は誤り・警告と別の印で数える
    expect(screen.getByTestId("row-missing-AE_MAIN-n1").textContent).toBe("form.rows.badge_missing")
    expect(screen.queryByTestId("row-problems-AE_MAIN-n1")).toBeNull()
    expect(screen.queryByTestId("rows-none-AE_MAIN")).toBeNull()
  })

  it("未入力の必須項目は誤り・警告と別の印で、帯の「未入力」でしぼる", () => {
    const p = props()
    const rows = p.rows.AE_MAIN.map((r) => (r.id === "3" ? { ...r, values: { ...r.values, AETERM: cell("") } } : r))
    renderPage({ ...p, rows: { AE_MAIN: rows } })
    expect(screen.getByTestId("row-missing-AE_MAIN-3")).toBeTruthy()
    expect(screen.queryByTestId("row-problems-AE_MAIN-3")).toBeNull()
    expect(screen.queryByTestId("row-missing-AE_MAIN-2")).toBeNull()
    filterTo(/^form\.rows\.missing/)
    expect(shownRows()).toEqual(["3"])
    filterTo(/^form\.rows\.problems/)
    expect(shownRows()).toEqual(["2"])
  })

  it("クエリの一覧から来たら、その行を開いて項目を目立たせ、項目まで動かす", () => {
    const scroll = vi.fn()
    vi.spyOn(HTMLElement.prototype, "scrollIntoView").mockImplementation(scroll)
    const p = props()
    renderPage({ ...p, queries: { ...p.queries!, open_query: 7, open_query_cell: "AE_MAIN.3.AEGR" } })
    expect(screen.getByTestId("AE_MAIN.3.AEGR")).toBeTruthy()
    expect(screen.queryByTestId("AE_MAIN.1.AETERM")).toBeNull()
    expect(document.querySelector('[data-cell="AE_MAIN.3.AEGR"]')!.getAttribute("data-highlight")).toBe("true")
    expect(scroll).toHaveBeenCalled()
  })

  it("1 つだけ選ぶ項目の control: checkbox は 1 番目の選択肢のチェックで出す（ほかの値が保存済みなら選択欄）", () => {
    renderPage(props())
    act(() => fireEvent.click(screen.getByTestId("rows-expand-AE_MAIN")))
    const box = screen.getByTestId("AE_MAIN.1.AEONGO-box") as HTMLInputElement
    expect(box.checked).toBe(false)
    expect(box.closest('[class*="Checkbox-root"]')!.textContent).toBe("はい") // 1 番目の選択肢のラベル
    act(() => fireEvent.click(box))
    expect((screen.getByTestId("AE_MAIN.1.AEONGO-box") as HTMLInputElement).checked).toBe(true)
    expect(screen.getByTestId("row-summary-AE_MAIN-1").textContent).toBe("発熱 ｜ Grade 2")
    expect(screen.queryByTestId("AE_MAIN.3.AEONGO-box")).toBeNull() // N が保存済み
    expect((screen.getByTestId("AE_MAIN.3.AEONGO") as HTMLInputElement).value).toBe("いいえ")
  })
})
