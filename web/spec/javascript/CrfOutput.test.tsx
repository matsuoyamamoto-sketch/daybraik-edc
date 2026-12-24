// 版の「出力」（DS-03 決定 11。2026-12-13 のユーザーの選択）を jsdom で描画する: 右上の「出力」のメニュー（CRF 仕様書（Excel）・
// CRF 仕様書（PDF・提出用。作る間と結果は知らせに出す）・CRF 見本・aCRF の窓・spec YAML）と、窓の選び方（種類・形式・言語・フォーム）から作る URL。HTML は新しいタブで開き、PDF は
// サーバの応答をダウンロードする（失敗はサーバの文を窓に出す）。aCRF は CDASH の変数だけ（SDTM の aCRF は出さない）
import { MantineProvider } from "@mantine/core"
import { notifications } from "@mantine/notifications"
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react"
import type { ReactNode } from "react"
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"

vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: { messages: {}, errors: {} } }),
  router: { post: vi.fn(), visit: vi.fn(), on: () => () => undefined },
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
  useForm: <T,>(initial: T) => ({ data: initial, processing: false, errors: {}, setData: vi.fn(), post: vi.fn() }),
}))

import CrfSampleModal, { crfSampleUrl, downloadName, type CrfForms } from "@/components/spec/CrfSampleModal"
import StudyVersionsOverview from "@/pages/StudyVersions/Overview"
import StudyVersionsShow from "@/pages/StudyVersions/Show"

type Props = Parameters<typeof StudyVersionsShow>[0]

const forms: CrfForms = {
  blank: [
    { oid: "DM", name: "背景" },
    { oid: "AE", name: "有害事象" },
  ],
  cdash: [
    { oid: "DM", name: "背景" },
    { oid: "AE", name: "有害事象" },
    { oid: "OLD", name: "旧フォーム" }, // 使用終了（aCRF だけに出す）
  ],
}

const props = (): Props => ({
  study: { id: 1, oid: "EX-001" },
  version: {
    label: "r2",
    kind: "下書き",
    created_at: "2026-12-13 10:00",
    created_by: "dm",
    channel: "画面",
    change_reason: "初版",
    source_documents: "",
    based_on: "r1",
    json_sha256: "abc",
    warnings: [],
  },
  changes_title: "",
  has_base: false,
  viewer: { study: [], visits: [], forms: [], codelists: [], checks: [], changes: [], roles: [] } as unknown as Props["viewer"],
  elements: { rows: [], counts: { unreviewed: 0, approved: 0, rejected: 0 }, human: [] },
  review: null,
  open_element: null,
  deploy: null,
  edit: null,
  urls: { export: "/export", versions: "/versions", preview: "/preview", crf_spec: "/studies/1/versions/r2/crf_spec", crf_sample: "/crf" },
  crf_forms: forms,
})

const wrap = (node: ReactNode) => render(<MantineProvider env="test">{node}</MantineProvider>)
const pick = (testId: string, label: string) =>
  act(() => fireEvent.click(screen.getByTestId(testId).querySelector(`input[value="${label}"]`)!))

beforeEach(() => window.history.replaceState(null, "", "/studies/1/versions/r2"))
afterEach(() => vi.restoreAllMocks())

describe("版の「出力」", () => {
  it("右上の「出力」のメニューに CRF 仕様書（Excel）・CRF 見本・aCRF・spec YAML を出し、見本は窓を開く", async () => {
    wrap(<StudyVersionsShow {...props()} />)
    act(() => fireEvent.click(screen.getByTestId("output-menu")))
    await waitFor(() => expect(screen.getByTestId("output-crf-spec")).toBeTruthy())
    expect(screen.getByTestId("output-crf-spec").getAttribute("href")).toBe("/studies/1/versions/r2/crf_spec")
    expect(screen.getByTestId("output-yaml").getAttribute("href")).toBe("/export")
    act(() => fireEvent.click(screen.getByTestId("output-crf-sample")))
    await waitFor(() => expect(screen.getByTestId("crf-kind")).toBeTruthy())
    expect(screen.getByText("study_build.output.kind_notes.blank")).toBeTruthy()
  })

  it("CRF 仕様書（PDF）はサーバの応答をダウンロードし、作る間と結果（失敗はサーバの文）を知らせに出す", async () => {
    const fetchMock = vi
      .fn()
      .mockResolvedValueOnce(new Response("Excel を PDF にする LibreOffice がサーバにありません。", { status: 503 }))
      .mockResolvedValueOnce(
        new Response(new Blob(["%PDF-1.7"]), {
          status: 200,
          headers: { "Content-Disposition": "attachment; filename*=UTF-8''EX-001_CRF%E4%BB%95%E6%A7%98%E6%9B%B8_r2.pdf" },
        }),
      )
    vi.stubGlobal("fetch", fetchMock)
    URL.createObjectURL = vi.fn(() => "blob:spec")
    URL.revokeObjectURL = vi.fn()
    const click = vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(() => undefined)
    const show = vi.spyOn(notifications, "show")
    const update = vi.spyOn(notifications, "update")
    wrap(<StudyVersionsShow {...props()} />)
    for (const expected of [
      { color: "red", message: "Excel を PDF にする LibreOffice がサーバにありません。" },
      { color: "teal", message: "study_build.output.pdf_done" },
    ]) {
      act(() => fireEvent.click(screen.getByTestId("output-menu")))
      await waitFor(() => expect(screen.getByTestId("output-crf-spec-pdf")).toBeTruthy())
      await act(async () => fireEvent.click(screen.getByTestId("output-crf-spec-pdf")))
      await waitFor(() => expect(update).toHaveBeenLastCalledWith(expect.objectContaining({ id: "crf-spec-pdf", loading: false, ...expected })))
    }
    expect(fetchMock).toHaveBeenCalledWith("/studies/1/versions/r2/crf_spec?out=pdf", { credentials: "same-origin" })
    expect(show).toHaveBeenCalledWith(expect.objectContaining({ id: "crf-spec-pdf", loading: true, message: "study_build.output.working" }))
    expect(click).toHaveBeenCalledTimes(1)
    vi.unstubAllGlobals()
  })

  it("選び方から URL を作る（フォームを選ばなければ forms[] を付けない）", () => {
    expect(crfSampleUrl("/crf", "blank", "ja", "html", null)).toBe("/crf?kind=blank&lang=ja&out=html")
    expect(crfSampleUrl("/crf", "cdash", "en", "pdf", ["AE", "CM"])).toBe("/crf?kind=cdash&lang=en&out=pdf&forms%5B%5D=AE&forms%5B%5D=CM")
    expect(downloadName("attachment; filename=\"x.pdf\"; filename*=UTF-8''EX-001_CRF%E8%A6%8B%E6%9C%AC_r2.pdf", "a.pdf")).toBe("EX-001_CRF見本_r2.pdf")
    expect(downloadName('attachment; filename="y.pdf"', "a.pdf")).toBe("y.pdf")
    expect(downloadName(null, "a.pdf")).toBe("a.pdf")
  })

  it("HTML は選んだ種類・言語・フォームで新しいタブに開く。aCRF は使用終了のフォームも選べ、見本に戻すと外れる", async () => {
    const open = vi.spyOn(window, "open").mockImplementation(() => null)
    const onClose = vi.fn()
    wrap(<CrfSampleModal opened onClose={onClose} url="/crf" forms={forms} />)
    expect(screen.getByText("study_build.output.forms_all")).toBeTruthy()
    pick("crf-kind", "cdash")
    pick("crf-lang", "en")
    act(() => fireEvent.click(screen.getByTestId("crf-forms-pick"))) // Radio の data-testid は input に付く
    expect((screen.getByTestId("crf-submit") as HTMLButtonElement).disabled).toBe(true) // 1 つも選んでいない
    act(() => fireEvent.click(screen.getByTestId("crf-forms")))
    act(() => fireEvent.click(screen.getByText("旧フォーム (OLD)")))
    act(() => fireEvent.click(screen.getByText("有害事象 (AE)")))
    act(() => fireEvent.click(screen.getByTestId("crf-submit")))
    expect(open).toHaveBeenCalledWith("/crf?kind=cdash&lang=en&out=html&forms%5B%5D=OLD&forms%5B%5D=AE", "_blank", "noopener")
    expect(onClose).toHaveBeenCalled()
    pick("crf-kind", "blank") // 見本では使用終了のフォームを選べない
    act(() => fireEvent.click(screen.getByTestId("crf-submit")))
    expect(open).toHaveBeenLastCalledWith("/crf?kind=blank&lang=en&out=html&forms%5B%5D=AE", "_blank", "noopener")
  })

  it("施設に限った付与の人の概要の画面: 概要の表と「CRF 見本」だけで、窓は CRF 見本の種類に限り切り替えを出さない（DS-03 11 章）", () => {
    const open = vi.spyOn(window, "open").mockImplementation(() => null)
    wrap(
      <StudyVersionsOverview
        study={{ id: 1, oid: "EX-001" }}
        version={{ label: "u1", kind: "UAT 版" }}
        viewer={{
          study: { name: "架空試験", phase: "II", protocol: "P-1", protocol_title: null, regulatory_category: "非 GCP", blinding: "二重盲検", languages: "ja", retention_years: 10 },
          events: [{ oid: "SCR", name: "スクリーニング", type: "予定", visitnum: 1, window: null, repeating: null, retired: null, forms: [{ oid: "DM", retired: null }] }],
          forms: [{ oid: "DM", name: "背景", retired: null }],
        } as Parameters<typeof StudyVersionsOverview>[0]["viewer"]}
        urls={{ crf_sample: "/crf" }}
        crf_forms={{ blank: forms.blank }}
      />,
    )
    expect(screen.queryByTestId("output-menu")).toBeNull() // CRF 仕様書・aCRF・spec YAML のメニューはない
    expect(screen.queryByTestId("viewer-tab-forms")).toBeNull()
    expect(screen.getByTestId("spec-matrix")).toBeTruthy()
    act(() => fireEvent.click(screen.getByTestId("site-crf-sample")))
    expect(screen.queryByTestId("crf-kind")).toBeNull()
    expect(screen.getByTestId("crf-kind-only").textContent).toBe("study_build.output.kinds.blank")
    act(() => fireEvent.click(screen.getByTestId("crf-submit")))
    expect(open).toHaveBeenCalledWith("/crf?kind=blank&lang=ja&out=html", "_blank", "noopener")
  })

  it("PDF はサーバの応答をダウンロードし、失敗したらサーバの文を窓に出す", async () => {
    const fetchMock = vi
      .fn()
      .mockResolvedValueOnce(new Response("PDF を作るブラウザがサーバにありません。", { status: 503 }))
      .mockResolvedValueOnce(
        new Response(new Blob(["%PDF-1.4"]), {
          status: 200,
          headers: { "Content-Disposition": "attachment; filename*=UTF-8''EX-001_CRF%E8%A6%8B%E6%9C%AC_r2.pdf" },
        }),
      )
    vi.stubGlobal("fetch", fetchMock)
    URL.createObjectURL = vi.fn(() => "blob:crf")
    URL.revokeObjectURL = vi.fn()
    const click = vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(() => undefined)
    const onClose = vi.fn()
    wrap(<CrfSampleModal opened onClose={onClose} url="/crf" forms={forms} />)
    pick("crf-format", "pdf")
    await act(async () => fireEvent.click(screen.getByTestId("crf-submit")))
    expect(fetchMock).toHaveBeenCalledWith("/crf?kind=blank&lang=ja&out=pdf", { credentials: "same-origin" })
    expect(screen.getByTestId("crf-error").textContent).toBe("PDF を作るブラウザがサーバにありません。")
    expect(onClose).not.toHaveBeenCalled()
    await act(async () => fireEvent.click(screen.getByTestId("crf-submit")))
    await waitFor(() => expect(click).toHaveBeenCalled())
    expect(onClose).toHaveBeenCalled()
    vi.unstubAllGlobals()
  })
})
