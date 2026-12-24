// 医療機関の辞書（DS-04 21 章。2026-12-18）を jsdom で描画する: 施設の追加の画面の施設名の補完（2 文字から待って候補を読む・選ぶと
// 施設名・英語名・医療機関コードを入れる・英語名のない医療機関では英語名を空に・読めなくても入力を続けられる・辞書がなければふつうの欄）と、
// 辞書の画面（今の辞書・入れ替え待ちと増減・入れ替えと取り消しの確かめ・取り込みの誤りの一覧・記録・出典）。
// Inertia（useForm・Link・router）は代わりのもの、fetch はスタブ
import { MantineProvider } from "@mantine/core"
import { ModalsProvider } from "@mantine/modals"
import { act, cleanup, fireEvent, render, screen, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"

const { formSend, routerPost } = vi.hoisted(() => ({ formSend: vi.fn(), routerPost: vi.fn() }))

vi.mock("@inertiajs/react", async () => {
  const React = await vi.importActual<typeof import("react")>("react")
  const { TEXT_JA } = await vi.importActual<typeof import("./textMessages")>("./textMessages")
  return {
    Head: () => null,
    Link: ({ children, href }: { children: ReactNode; href: string }) => <a href={href}>{children}</a>,
    usePage: () => ({ props: { messages: TEXT_JA, errors: {} } }),
    router: { post: routerPost, on: () => () => {} },
    useForm: <T extends Record<string, unknown>>(initial: T) => {
      const [data, setState] = React.useState(initial)
      return {
        data,
        processing: false,
        errors: {},
        setData: (key: keyof T | ((d: T) => T), value?: unknown) =>
          setState((d) => (typeof key === "function" ? key(d) : { ...d, [key]: value })),
        post: (url: string) => formSend("post", url, data),
      }
    },
  }
})

import AdminInstitutions, { type ImportRecord } from "@/pages/Admin/Institutions"
import StudySitesNew from "@/pages/StudySites/New"
import { SEARCH_DELAY_MS } from "@/components/InstitutionNameInput"

const wrap = (node: ReactNode) =>
  render(
    <MantineProvider env="test">
      <ModalsProvider>{node}</ModalsProvider>
    </MantineProvider>,
  )

const TOKYO = {
  code: "1311234567",
  name_ja: "架空大学病院",
  name_en: "Fictional University Hospital",
  kind: "hospital" as const,
  prefecture: "東京都",
  postal_code: "1000001",
  address: "架空区架空町1-1",
}
const CLINIC = { ...TOKYO, code: "1311234568", name_ja: "架空クリニック", name_en: null, kind: "clinic" as const }
const sources = [{ label: "地方厚生局", url: "https://example.invalid/list" }]
const directory = { code_as_of: "2026-12-01", name_en_as_of: "2026-06-01", sources }
const urls = { create: "/studies/7/sites", list: "/studies/7/sites", institutions: "/studies/7/sites/institutions" }
const study = { id: 7, oid: "DEMO-001" }

let fetchMock: ReturnType<typeof vi.fn>
beforeEach(() => {
  cleanup()
  formSend.mockReset()
  routerPost.mockReset()
  vi.useFakeTimers({ shouldAdvanceTime: true })
  fetchMock = vi.fn(async () => ({ ok: true, json: async () => ({ items: [TOKYO, CLINIC] }) }))
  vi.stubGlobal("fetch", fetchMock)
})
afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
})

const nameInput = () => screen.getByLabelText(/sites\.fields\.name_ja/) as HTMLInputElement
const typeName = async (value: string) => {
  fireEvent.change(nameInput(), { target: { value } })
  await act(async () => {
    vi.advanceTimersByTime(SEARCH_DELAY_MS + 10)
  })
}

describe("施設の追加の画面の施設名の補完", () => {
  const renderNew = (dir: typeof directory | null = directory) =>
    wrap(<StudySitesNew study={study} defaults={{ timezone: "Asia/Tokyo" }} next_site_code="001" directory={dir} urls={urls} />)

  it("2 文字から待って候補を読み、選ぶと施設名・英語名・医療機関コードを入れて送る", async () => {
    renderNew()
    await typeName("架")
    expect(fetchMock).not.toHaveBeenCalled()
    await typeName("架空 大学")
    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(fetchMock.mock.calls[0][0]).toBe("/studies/7/sites/institutions?q=%E6%9E%B6%E7%A9%BA+%E5%A4%A7%E5%AD%A6")
    const options = await screen.findByTestId("institution-options")
    expect(within(options).getByText("架空大学病院")).toBeTruthy()
    expect(within(options).getByText("1311234567")).toBeTruthy()
    expect(within(options).getByText("institutions.search.no_name_en")).toBeTruthy() // 英語名のない候補
    fireEvent.click(within(options).getByText("架空大学病院"))
    expect(nameInput().value).toBe("架空大学病院")
    expect((screen.getByLabelText(/sites\.fields\.name_en/) as HTMLInputElement).value).toBe("Fictional University Hospital")
    expect((screen.getByLabelText(/sites\.fields\.institution_code/) as HTMLInputElement).value).toBe("1311234567")
    fireEvent.click(screen.getByRole("button", { name: "sites.add.submit" }))
    expect(formSend).toHaveBeenCalledWith(
      "post",
      "/studies/7/sites",
      expect.objectContaining({ name_ja: "架空大学病院", name_en: "Fictional University Hospital", institution_code: "1311234567" }),
    )
    expect(screen.getByTestId("institution-attribution").textContent).toContain("https://example.invalid/list")
  })

  it("英語名のない医療機関を選ぶと、前に入れた英語名を残さない。選んだ後も欄は直せる", async () => {
    renderNew()
    fireEvent.change(screen.getByLabelText(/sites\.fields\.name_en/), { target: { value: "Old Name" } })
    await typeName("架空クリ")
    fireEvent.click(within(await screen.findByTestId("institution-options")).getByText("架空クリニック"))
    expect((screen.getByLabelText(/sites\.fields\.name_en/) as HTMLInputElement).value).toBe("")
    expect((screen.getByLabelText(/sites\.fields\.institution_code/) as HTMLInputElement).value).toBe("1311234568")
    fireEvent.change(nameInput(), { target: { value: "架空クリニック分院" } })
    expect(nameInput().value).toBe("架空クリニック分院")
  })

  it("候補がなければそう示し、読めなくても入力を続けられる", async () => {
    fetchMock.mockResolvedValueOnce({ ok: true, json: async () => ({ items: [] }) })
    renderNew()
    await typeName("該当なし")
    expect(await screen.findByText("institutions.search.no_match")).toBeTruthy()
    fetchMock.mockResolvedValueOnce({ ok: false, status: 500, json: async () => ({}) })
    await typeName("該当なし2")
    expect(await screen.findByText("institutions.search.failed")).toBeTruthy()
    expect(nameInput().value).toBe("該当なし2")
  })

  it("辞書がなければふつうの入力の欄で、候補を読まず出典も出さない", async () => {
    renderNew(null)
    await typeName("架空大学")
    expect(fetchMock).not.toHaveBeenCalled()
    expect(screen.queryByTestId("institution-attribution")).toBeNull()
    expect(nameInput().placeholder).toBe("")
  })
})

describe("医療機関の辞書の画面", () => {
  const record = (over: Partial<ImportRecord>): ImportRecord => ({
    id: 1,
    status: "applied",
    status_label: "今の辞書",
    file_name: "institutions.csv",
    file_sha256: "ab".repeat(32),
    row_count: 96656,
    hospital_count: 7921,
    name_en_count: 70002,
    code_as_of: "2026-12-01",
    name_en_as_of: "2026-06-01",
    staged: "架空 太郎 2026/12/18 10:00",
    decided: "架空 太郎 2026/12/18 10:05",
    superseded_at: null,
    ...over,
  })
  const base = { history: [], file_errors: [], columns: ["institution_code", "name_ja"], sources, urls: { upload: "/admin/institutions" } }

  it("辞書がなければそう示し、取り込みの欄と出典を出す。誤りは行番号付きで並べる", () => {
    wrap(
      <AdminInstitutions
        {...base}
        current={null}
        staged={null}
        file_errors={[
          { line: 0, message: "文字コードが違う" },
          { line: 3, message: "医療機関コードが違う" },
        ]}
      />,
    )
    expect(screen.getByText("institutions.admin.no_current")).toBeTruthy()
    expect(screen.getByRole("button", { name: "institutions.admin.upload" })).toBeTruthy()
    const errors = screen.getByTestId("file-errors")
    expect(errors.textContent).toContain("文字コードが違う")
    expect(errors.textContent).toContain("institutions.admin.line: 医療機関コードが違う")
    expect(screen.getByTestId("institution-attribution").textContent).toContain("https://example.invalid/list")
  })

  it("入れ替え待ちがあれば増減と例を出し、取り込みの欄は出さない。入れ替えは確かめてから送る", async () => {
    const staged = {
      ...record({ id: 2, status: "staged", status_label: "入れ替え待ち", decided: null }),
      diff: {
        added: { count: 12, samples: [{ ...TOKYO }] },
        removed: { count: 0, samples: [] },
        changed: { count: 3, samples: [{ ...CLINIC, old_name_ja: "旧架空クリニック", old_name_en: null }] },
      },
      urls: { apply: "/admin/institutions/2/apply", discard: "/admin/institutions/2/discard" },
    }
    wrap(<AdminInstitutions {...base} current={record({})} staged={staged} history={[staged, record({})]} />)
    expect(screen.queryByRole("button", { name: "institutions.admin.upload" })).toBeNull()
    expect(within(screen.getByTestId("diff-added")).getByText("12")).toBeTruthy()
    expect(within(screen.getByTestId("diff-removed")).getByText("institutions.admin.diff_none")).toBeTruthy()
    expect(screen.getByTestId("diff-changed").textContent).toContain("institutions.admin.changed_from")
    expect(within(screen.getByTestId("history")).getAllByRole("row")).toHaveLength(3)
    fireEvent.click(screen.getByRole("button", { name: "institutions.admin.apply" }))
    expect(routerPost).not.toHaveBeenCalled()
    const dialog = await screen.findByRole("dialog")
    fireEvent.click(within(dialog).getByRole("button", { name: "institutions.admin.apply" }))
    expect(routerPost).toHaveBeenCalledWith("/admin/institutions/2/apply", {}, expect.anything())
  })

  it("取り込みはファイルを送る", () => {
    const { container } = wrap(<AdminInstitutions {...base} current={null} staged={null} />)
    const file = new File(["institution_code"], "institutions.csv", { type: "text/csv" })
    // Mantine の FileInput は見出しがボタンに付き、ファイルの選択は隠れた input[type=file]
    fireEvent.change(container.ownerDocument.querySelector('input[type="file"]') as HTMLInputElement, { target: { files: [file] } })
    fireEvent.click(screen.getByRole("button", { name: "institutions.admin.upload" }))
    expect(formSend).toHaveBeenCalledWith("post", "/admin/institutions", { institution_file: file })
  })
})
