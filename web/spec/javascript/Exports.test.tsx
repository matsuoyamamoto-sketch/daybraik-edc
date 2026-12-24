// 出力の画面（DS-12 7 章）を jsdom で描画する: 依頼のフォーム（文字コード・言語・identifiable を送る）、自分の依頼の一覧（状態・ファイル・
// 作成中の動く帯と経過時間）、作成中の 5 秒ごとの読み直し、経過時間の文、ダミーデータの条件（決定 23）。Inertia（router・usePage・useForm）は
// 代わりのもの（transform は送る前に通す）。記録の出力（15-6）: 種類ごとの条件の欄（期間・施設）、文字コードは CSV のときだけ、
// 監査証跡の画面の「出力」の窓（今の絞り込みのまま依頼する。DS-12 決定 18）
import { MantineProvider } from "@mantine/core"
import { act, fireEvent, render, screen, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"
import type { AuditExport, ExportJob, ExportKind, ExportsProps } from "@/types/exports"

const { formPost, routerPost, reload, pageProps } = vi.hoisted(() => ({
  formPost: vi.fn(),
  routerPost: vi.fn(),
  reload: vi.fn(),
  pageProps: { messages: {}, errors: {} as Record<string, string> },
}))

vi.mock("@inertiajs/react", async () => {
  const React = await vi.importActual<typeof import("react")>("react")
  return {
    Head: () => null,
    usePage: () => ({ props: pageProps }),
    router: { post: routerPost, reload, on: () => () => undefined, visit: vi.fn(), get: vi.fn() },
    useForm: <T extends Record<string, unknown>>(initial: T) => {
      const [data, setState] = React.useState(initial)
      const transformer = React.useRef<(d: T) => unknown>((d) => d)
      return {
        data,
        processing: false,
        errors: {},
        setData: (key: keyof T | ((d: T) => T), value?: unknown) => setState((d) => (typeof key === "function" ? key(d) : { ...d, [key]: value })),
        transform: (fn: (d: T) => unknown) => {
          transformer.current = fn
        },
        post: (url: string) => formPost(url, transformer.current(data)),
      }
    },
  }
})

import AuditExportButton from "@/components/audit/AuditExportButton"
import ExportsIndex, { POLL_MS, elapsedText, formatBytes } from "@/pages/Exports/Index"

const wrap = (node: ReactNode) => render(<MantineProvider env="test">{node}</MantineProvider>)
const chooseKind = (label: string) => {
  act(() => fireEvent.click(screen.getByTestId("export-kind")))
  act(() => fireEvent.click(screen.getByRole("option", { name: label })))
}
const SITES = [{ value: "11", label: "11 架空病院" }, { value: "12", label: "12 架空医院" }]
const CSV_SAS = [{ value: "csv", label: "CSV" }, { value: "sas", label: "SAS" }]
const CSV_PDF = [{ value: "csv", label: "CSV" }, { value: "pdf", label: "PDF" }]
const kindOf = (extra: Partial<ExportKind> & { value: string; label: string }): ExportKind => ({
  help: `exports.kind_help.${extra.value}`, formats: CSV_PDF, required: null, record: true, fields: [], sites: [], identifiable: false, ...extra,
})
const DATA = kindOf({ value: "data", label: "データ", formats: CSV_SAS, required: "csv", record: false,
                      fields: ["cutoff", "include_in_progress", "sites"], sites: SITES, identifiable: true })
const DUMMY = kindOf({ value: "dummy", label: "ダミーデータ", formats: CSV_SAS, required: "csv", record: false,
                       fields: ["subjects", "site_count", "seed", "missing_rate"] })

const job = (extra: Partial<ExportJob> = {}): ExportJob => ({
  id: 1, number: "exp_01JABCDEFGHJKMNPQRSTVWXYZ0", kind: "data", kind_label: "データ", formats: ["CSV"],
  conditions: "日本語・UTF-8（BOM 付き）・すべての施設", identifiable: false, status: "done", status_label: "完了",
  requested_at: "2026-12-14 10:00（JST）", snapshot_at: "2026-12-14 10:00:03（JST）", expires_at: "2026-12-21 10:00（JST）", elapsed: null,
  files: [
    { name: "EX-001_data_20261214T010003Z.zip", rows: 120, bytes: 20480, url: "/studies/3/exports/1/files/EX-001_data_20261214T010003Z.zip" },
  ],
  password_url: "/studies/3/exports/1/password", warnings: 0, error: null, ...extra,
})

const props = (extra: Partial<ExportsProps> = {}): ExportsProps => ({
  study: { id: 3, oid: "EX-001" },
  kinds: [DATA],
  encodings: [{ value: "utf8", label: "UTF-8（BOM 付き）" }, { value: "cp932", label: "Shift_JIS（cp932）" }],
  langs: [{ value: "ja", label: "日本語" }, { value: "en", label: "英語" }],
  defaults: { label_lang: "ja", encoding: "utf8" },
  dummy: {
    subjects: { default: 20, min: 1, max: 1000 },
    site_count: { default: 2, min: 1, max: 20 },
    missing_rate: { default: 5, min: 0, max: 50 },
    seed_max: 2147483647,
  },
  key_open: false,
  jobs: [job()],
  poll: false,
  urls: { create: "/studies/3/exports" },
  ...extra,
})

beforeEach(() => {
  formPost.mockClear()
  routerPost.mockClear()
  reload.mockClear()
})
afterEach(() => vi.useRealTimers())

const withDummy = (extra: Partial<ExportsProps> = {}) =>
  props({
    ...extra,
    kinds: [DATA, DUMMY],
  })

describe("出力の画面", () => {
  it("ダミーデータを選ぶと、施設・identifiable の代わりに症例数・施設数・欠測の割合・シード値を入れて依頼する（決定 23）", () => {
    wrap(<ExportsIndex {...withDummy()} />)
    fireEvent.click(screen.getByTestId("export-identifiable"))
    expect(screen.queryByTestId("export-dummy")).toBeNull()
    chooseKind("ダミーデータ")
    expect(screen.queryByTestId("export-sites")).toBeNull()
    expect(screen.queryByTestId("export-identifiable")).toBeNull()
    expect(screen.getByText("exports.kind_help.dummy")).toBeTruthy()
    expect((screen.getByTestId("export-dummy-subjects") as HTMLInputElement).value).toBe("20")
    expect((screen.getByTestId("export-dummy-seed") as HTMLInputElement).value).toBe("")
    fireEvent.change(screen.getByTestId("export-dummy-subjects"), { target: { value: "50" } })
    fireEvent.click(screen.getByTestId("export-submit"))
    expect(formPost).toHaveBeenLastCalledWith("/studies/3/exports", {
      kind: "dummy", formats: ["csv"], include_identifiable: false,
      options: { label_lang: "ja", encoding: "utf8", subjects: 50, site_count: 2, missing_rate: 5, seed: null },
    })
    fireEvent.change(screen.getByTestId("export-dummy-seed"), { target: { value: "123" } })
    fireEvent.click(screen.getByTestId("export-submit"))
    expect(formPost.mock.lastCall?.[1].options).toMatchObject({ seed: 123 })
  })

  it("種類・形式・文字コード・言語・identifiable を選んで依頼する。CSV はいつも付け、SAS は選べる（読込プログラム。DS-12 4.6）", () => {
    wrap(<ExportsIndex {...props()} />)
    const csv = within(screen.getByTestId("export-format-csv").closest(".mantine-Checkbox-root") as HTMLElement).getByRole("checkbox")
    const sas = within(screen.getByTestId("export-format-sas").closest(".mantine-Checkbox-root") as HTMLElement).getByRole("checkbox")
    expect((csv as HTMLInputElement).checked).toBe(true)
    expect((csv as HTMLInputElement).disabled).toBe(true)
    expect((sas as HTMLInputElement).checked).toBe(false)
    expect(screen.queryByText(/exports.sas_help/)).toBeNull()
    fireEvent.click(sas)
    expect(screen.getByText(/exports.sas_help/)).toBeTruthy()
    fireEvent.click(within(screen.getByTestId("export-encoding")).getByText("Shift_JIS（cp932）"))
    fireEvent.click(within(screen.getByTestId("export-lang")).getByText("英語"))
    fireEvent.click(screen.getByTestId("export-identifiable"))
    expect(screen.getByText(/exports.encoding_help/)).toBeTruthy()
    fireEvent.click(screen.getByTestId("export-submit"))
    expect(formPost).toHaveBeenCalledWith("/studies/3/exports", {
      kind: "data", formats: ["csv", "sas"], options: { label_lang: "en", encoding: "cp932", sites: [], cutoff: null, include_in_progress: false },
      include_identifiable: true,
    })
  })

  it("データにはカットオフ日を入れられ、日付の形で送る。ダミーデータには出さない（決定 24）", () => {
    wrap(<ExportsIndex {...withDummy()} />)
    expect(screen.getByText("exports.cutoff_help")).toBeTruthy()
    const input = screen.getByTestId("export-cutoff")
    fireEvent.change(input, { target: { value: "2026-06-30" } })
    fireEvent.blur(input)
    fireEvent.click(screen.getByTestId("export-submit"))
    expect(formPost.mock.lastCall?.[1].options).toEqual({ label_lang: "ja", encoding: "utf8", sites: [], cutoff: "2026-06-30", include_in_progress: false })
    chooseKind("ダミーデータ")
    expect(screen.queryByTestId("export-cutoff")).toBeNull()
    fireEvent.click(screen.getByTestId("export-submit"))
    expect(formPost.mock.lastCall?.[1].options).not.toHaveProperty("cutoff")
  })

  it("データには入力中のデータも含めるかを選べ、既定は含めない。ダミーデータには出さない（決定 28）", () => {
    wrap(<ExportsIndex {...withDummy()} />)
    const box = within(screen.getByTestId("export-in-progress").closest(".mantine-Checkbox-root") as HTMLElement).getByRole("checkbox")
    expect((box as HTMLInputElement).checked).toBe(false)
    expect(screen.getByText("exports.in_progress_help")).toBeTruthy()
    fireEvent.click(box)
    fireEvent.click(screen.getByTestId("export-submit"))
    expect(formPost.mock.lastCall?.[1].options).toMatchObject({ include_in_progress: true })
    chooseKind("ダミーデータ")
    expect(screen.queryByTestId("export-in-progress")).toBeNull()
    fireEvent.click(screen.getByTestId("export-submit"))
    expect(formPost.mock.lastCall?.[1].options).not.toHaveProperty("include_in_progress")
  })

  it("キーオープン済みの試験は、データの出力に割付群が入ると出す（ダミーデータには出さない。DS-09 8.1）", () => {
    const { unmount } = wrap(<ExportsIndex {...withDummy()} />)
    expect(screen.queryByTestId("export-key-open")).toBeNull()
    unmount()
    wrap(<ExportsIndex {...withDummy({ key_open: true })} />)
    expect(screen.getByTestId("export-key-open").textContent).toContain("exports.key_open_note")
    chooseKind("ダミーデータ")
    expect(screen.queryByTestId("export-key-open")).toBeNull()
  })

  it("export.identifiable がなければ値を含める欄を出さない。依頼できる種類がなければフォームを出さない", () => {
    const { unmount } = wrap(<ExportsIndex {...props({ kinds: [{ ...DATA, identifiable: false }] })} />)
    expect(screen.queryByTestId("export-identifiable")).toBeNull()
    unmount()
    wrap(<ExportsIndex {...props({ kinds: [] })} />)
    expect(screen.queryByTestId("export-form")).toBeNull()
  })

  it("完了の行に zip のリンク（行数・大きさ）を出し、失敗の行に理由を出す", () => {
    wrap(<ExportsIndex {...props({ jobs: [job(), job({ id: 2, number: "exp_2", status: "failed", status_label: "失敗", files: [], snapshot_at: null, expires_at: null, error: "IOError: 書けない" })] })} />)
    const done = screen.getByTestId("export-job-exp_01JABCDEFGHJKMNPQRSTVWXYZ0")
    const links = within(done).getAllByTestId("export-file")
    expect(links.map((a) => a.getAttribute("href"))).toEqual(["/studies/3/exports/1/files/EX-001_data_20261214T010003Z.zip"])
    expect(done.textContent).toContain("20.0 KB")
    expect(within(done).queryByTestId("export-progress")).toBeNull()
    expect(screen.getByTestId("export-job-exp_2").textContent).toContain("IOError: 書けない")
  })

  it("「パスワードを表示」を押したときだけ取りに行って出し、隠せる。ダミーデータと完了でない行には出さない（DS-12 7.7）", async () => {
    const fetchMock = vi.fn(async () => new Response(JSON.stringify({ password: "ABCDE-23456-FGHJK-789MN" }), { status: 200 }))
    vi.stubGlobal("fetch", fetchMock)
    wrap(<ExportsIndex {...props({ jobs: [job(), job({ id: 2, number: "exp_2", kind: "dummy", password_url: null })] })} />)
    expect(within(screen.getByTestId("export-job-exp_2")).queryByTestId("export-password-show")).toBeNull()
    expect(fetchMock).not.toHaveBeenCalled()
    fireEvent.click(screen.getByTestId("export-password-show"))
    expect((await screen.findByTestId("export-password")).textContent).toBe("ABCDE-23456-FGHJK-789MN")
    expect(fetchMock).toHaveBeenCalledWith("/studies/3/exports/1/password", expect.objectContaining({ method: "POST" }))
    fireEvent.click(screen.getByText("exports.password.hide"))
    expect(screen.queryByTestId("export-password")).toBeNull()
    vi.unstubAllGlobals()
  })

  it("断られたら DB の規則の文を、ほかの失敗は決まった文を出す", async () => {
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(new Response(JSON.stringify({ message: "ダウンロード期限を過ぎています" }), { status: 422 }))
      .mockResolvedValueOnce(new Response("oops", { status: 500 }))
    vi.stubGlobal("fetch", fetchMock)
    wrap(<ExportsIndex {...props()} />)
    fireEvent.click(screen.getByTestId("export-password-show"))
    expect((await screen.findByRole("alert")).textContent).toBe("ダウンロード期限を過ぎています")
    fireEvent.click(screen.getByTestId("export-password-show"))
    expect(await screen.findByText("exports.password.failed")).toBeTruthy()
    vi.unstubAllGlobals()
  })

  it("作成中の行に動く帯と依頼からの経過時間を出し、5 秒ごとに読み直す", () => {
    vi.useFakeTimers()
    wrap(<ExportsIndex {...props({ poll: true, jobs: [job({ status: "queued", status_label: "処理待ち", files: [], snapshot_at: null, expires_at: null, elapsed: 3 })] })} />)
    expect(screen.getByTestId("export-polling")).toBeTruthy()
    const progress = screen.getByTestId("export-progress")
    expect(progress.textContent).toContain("exports.elapsed_sec")
    act(() => {
      vi.advanceTimersByTime(POLL_MS)
    })
    expect(reload).toHaveBeenCalledWith({ only: ["jobs", "poll"] })
    expect(reload).toHaveBeenCalledTimes(1)
  })

  it("作成中でなければ読み直さない", () => {
    vi.useFakeTimers()
    wrap(<ExportsIndex {...props()} />)
    act(() => {
      vi.advanceTimersByTime(POLL_MS * 3)
    })
    expect(reload).not.toHaveBeenCalled()
    expect(screen.queryByTestId("export-polling")).toBeNull()
  })

  it("記録の種類（15-6）: 監査証跡は期間だけ、クエリは選べる施設だけを出し、文字コードは CSV を選んだときだけ送る", () => {
    const audit = kindOf({ value: "audit_trail", label: "監査証跡", fields: ["period"], identifiable: true })
    const queries = kindOf({ value: "queries", label: "クエリの履歴", fields: ["sites"], sites: [SITES[1]] })
    wrap(<ExportsIndex {...props({ kinds: [audit, queries] })} />)
    expect(screen.getByTestId("export-kind-help").textContent).toContain("exports.record_help")
    expect(screen.queryByTestId("export-sites")).toBeNull()
    expect(screen.queryByTestId("export-cutoff")).toBeNull()
    expect(screen.queryByTestId("export-in-progress")).toBeNull()
    for (const [id, value] of [["export-from", "2026-12-01"], ["export-to", "2026-12-15"]]) {
      fireEvent.change(screen.getByTestId(id), { target: { value } })
      fireEvent.blur(screen.getByTestId(id))
    }
    fireEvent.click(screen.getByTestId("export-identifiable"))
    fireEvent.click(screen.getByTestId("export-format-pdf"))
    fireEvent.click(screen.getByTestId("export-submit"))
    expect(formPost).toHaveBeenLastCalledWith("/studies/3/exports", {
      kind: "audit_trail", formats: ["csv", "pdf"], include_identifiable: true,
      options: { label_lang: "ja", encoding: "utf8", from: "2026-12-01", to: "2026-12-15" },
    })
    // PDF だけなら文字コードの欄を出さず、送らない
    fireEvent.click(screen.getByTestId("export-format-csv"))
    expect(screen.queryByTestId("export-encoding")).toBeNull()
    fireEvent.click(screen.getByTestId("export-submit"))
    expect(formPost.mock.lastCall?.[1]).toMatchObject({ formats: ["pdf"], options: { label_lang: "ja", from: "2026-12-01", to: "2026-12-15" } })
    expect(formPost.mock.lastCall?.[1].options).not.toHaveProperty("encoding")
    // 種類を変えると、その種類の条件だけ（施設を限った付与の人には、その施設だけが選べる）
    chooseKind("クエリの履歴")
    expect(screen.queryByTestId("export-period")).toBeNull()
    expect(screen.queryByTestId("export-identifiable")).toBeNull()
    act(() => fireEvent.click(screen.getByTestId("export-sites")))
    expect(screen.queryByRole("option", { name: "11 架空病院" })).toBeNull()
    act(() => fireEvent.click(screen.getByRole("option", { name: "12 架空医院" })))
    fireEvent.click(screen.getByTestId("export-submit"))
    expect(formPost).toHaveBeenLastCalledWith("/studies/3/exports", {
      kind: "queries", formats: ["csv"], include_identifiable: false, options: { label_lang: "ja", encoding: "utf8", sites: ["12"] },
    })
  })

  it("監査証跡の画面の「出力」は、今の絞り込み（並びを除く）のまま形式・言語・identifiable を選んで依頼する（DS-12 決定 18）", () => {
    const exp: AuditExport = {
      kind: "audit_trail", url: "/studies/3/exports", formats: CSV_PDF,
      encodings: [{ value: "utf8", label: "UTF-8（BOM 付き）" }, { value: "cp932", label: "Shift_JIS（cp932）" }],
      langs: [{ value: "ja", label: "日本語" }, { value: "en", label: "英語" }],
      defaults: { label_lang: "ja", encoding: "utf8" }, can_identifiable: true,
    }
    wrap(<AuditExportButton exp={exp} filters={{ subject: "001", from: "2026-12-01", order: "asc" }} />)
    fireEvent.click(screen.getByTestId("audit-export"))
    expect(screen.getByTestId("audit-export-filters").textContent).not.toContain("order")
    fireEvent.click(screen.getByTestId("audit-export-format-pdf"))
    fireEvent.click(within(screen.getByTestId("audit-export-lang")).getByText("英語"))
    fireEvent.click(screen.getByTestId("audit-export-identifiable"))
    fireEvent.click(screen.getByTestId("audit-export-submit"))
    expect(routerPost).toHaveBeenLastCalledWith(
      "/studies/3/exports",
      { kind: "audit_trail", formats: ["csv", "pdf"], include_identifiable: true,
        options: { label_lang: "en", encoding: "utf8", subject: "001", from: "2026-12-01" } },
      expect.anything(),
    )
  })

  it("監査証跡の画面の「出力」: export.identifiable がなければ値を含める欄を出さず、PDF だけなら文字コードを送らない", () => {
    const exp: AuditExport = {
      kind: "access_log", url: "/admin/audit/exports", formats: CSV_PDF, encodings: [{ value: "utf8", label: "UTF-8" }],
      langs: [{ value: "ja", label: "日本語" }], defaults: { label_lang: "ja", encoding: "utf8" }, can_identifiable: false,
    }
    wrap(<AuditExportButton exp={exp} filters={{}} />)
    fireEvent.click(screen.getByTestId("audit-export"))
    expect(screen.getByTestId("audit-export-filters").textContent).toBe("exports.audit_export.no_filters")
    expect(screen.queryByTestId("audit-export-identifiable")).toBeNull()
    fireEvent.click(screen.getByTestId("audit-export-format-pdf"))
    fireEvent.click(screen.getByTestId("audit-export-format-csv"))
    expect(screen.queryByTestId("audit-export-encoding")).toBeNull()
    fireEvent.click(screen.getByTestId("audit-export-submit"))
    expect(routerPost.mock.lastCall?.[1]).toEqual({ kind: "access_log", formats: ["pdf"], include_identifiable: false, options: { label_lang: "ja" } })
  })

  it("経過時間は 1 分未満を秒、それ以上を分と秒で書く。大きさは B・KB・MB", () => {
    const t = (key: string, vars?: Record<string, string | number | null | undefined>) => `${key}:${JSON.stringify(vars)}`
    expect(elapsedText(t, 42)).toBe('exports.elapsed_sec:{"s":42}')
    expect(elapsedText(t, 125)).toBe('exports.elapsed_min:{"m":2,"s":5}')
    expect([formatBytes(900), formatBytes(2048), formatBytes(3 * 1024 * 1024)]).toEqual(["900 B", "2.0 KB", "3.0 MB"])
  })
})
