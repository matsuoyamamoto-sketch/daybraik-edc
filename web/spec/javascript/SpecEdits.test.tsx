// 画面編集（DS-03 決定 3・10、11.1。2026-12-12 のユーザーの選択）を jsdom で描画する: 行の「編集」→ 右のパネル → 「編集中に入れる」
// （その PC のブラウザに改訂の番号といっしょに残す）、上の帯と「変更を確かめる」の窓（plan の JSON・変更理由 5 文字以上・適用の送信）、
// 別の改訂を基にした直しは古いとして適用させない、適用した後は消す。Inertia はテストの代わりのものに置き換える（文言はキーのまま出る）
import { MantineProvider } from "@mantine/core"
import { ModalsProvider } from "@mantine/modals"
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react"
import type { ReactNode } from "react"
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"

const { post } = vi.hoisted(() => ({ post: vi.fn() }))

vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: { messages: {}, errors: {} } }),
  router: { post, visit: vi.fn(), on: () => () => undefined },
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
  useForm: <T,>(initial: T) => ({ data: initial, processing: false, errors: {}, setData: vi.fn(), post: vi.fn() }),
}))

import { rangeEdit, textEdit } from "@/lib/specEdits"
import StudyVersionsShow from "@/pages/StudyVersions/Show"
import type { EditPreview, SpecEditProps, SpecItem, SpecView } from "@/types/spec_view"

type Props = Parameters<typeof StudyVersionsShow>[0]
const KEY = "edc.spec_edits.7.1"

const item = (over: Partial<SpecItem>): SpecItem => ({
  oid: "WEIGHT",
  key: "VS.WEIGHT",
  label: "体重",
  data_type: "小数",
  length: null,
  digits: null,
  codelist: null,
  unit: "kg",
  range: "20〜250",
  required: false,
  control: "数値",
  show_if: null,
  derivation: null,
  help: null,
  identifiable: false,
  ai_exposure: "そのまま",
  cdash: null,
  sdv: false,
  retired: null,
  origin: null,
  source: null,
  cutoff: null,
  ...over,
})

const viewer: SpecView = {
  study: {
    name: "架空試験",
    phase: "II",
    protocol: "EX-001",
    protocol_title: null,
    regulatory_category: "治験（GCP）",
    blinding: "二重盲検",
    languages: "ja, en",
    retention_years: 25,
  },
  events: [
    { oid: "SCR", name: "スクリーニング", type: "予定", visitnum: 1, window: null, repeating: null, retired: null, forms: [] },
    { oid: "RAND", name: "割付", type: "予定", visitnum: 2, window: null, repeating: null, retired: null, forms: [] },
  ],
  forms: [
    {
      oid: "VS",
      name: "バイタルサイン",
      instructions: null,
      sdv: false,
      retired: null,
      origin: null,
      source: null,
      visits: [],
      datasets: ["VS"],
      common: [],
      groups: [
        {
          oid: "VS_MAIN",
          label: null,
          repeating: false,
          summary: null,
          summary_default: true,
          items: [item({}), item({ oid: "VSDAT", key: "VS.VSDAT", label: "測定日", data_type: "日付", unit: null, range: null })],
        },
      ],
    },
  ],
  codelists: [
    {
      oid: "CL.ECOG",
      name: "ECOG PS",
      data_type: "integer",
      ct: "",
      used_by: [],
      auto: false,
      items: [{ code: "0", decode: "0: 無症状", retired: null }],
    },
    {
      oid: "CL.ARM",
      name: "割付群",
      data_type: "text",
      ct: "",
      used_by: ["SUBJECTS.ARMCD"],
      auto: true,
      items: [{ code: "A", decode: "XY-123 群", retired: null }],
    },
  ],
  subjects: [],
  checks: [],
  changes: [],
}

const editProps = (over: Partial<SpecEditProps> = {}): SpecEditProps => ({
  revision: 2,
  storage_key: KEY,
  applied_from: null,
  urls: { plan: "/studies/1/versions/r2/edit/plan", apply: "/studies/1/versions/r2/edit" },
  values: {
    items: {
      "VS.WEIGHT": {
        label: { ja: "体重", en: "Weight" },
        help: null,
        range: { min: 20, max: 250 },
        required: false,
        numeric: true,
        date: false,
        cutoff_date: false,
        cutoff_items: null,
      },
      "VS.VSDAT": {
        label: { ja: "測定日", en: "" },
        help: null,
        range: null,
        required: true,
        numeric: false,
        date: true,
        cutoff_date: true,
        cutoff_items: ["SYSBP"],
      },
    },
    forms: { VS: { name: { ja: "バイタルサイン", en: "" }, instructions: null, groups: [{ oid: "VS_MAIN", label: null }] } },
    events: {
      SCR: {
        name: { ja: "スクリーニング", en: "Screening" },
        forms: [
          { oid: "IC", name: "同意取得", retired: false },
          { oid: "DM", name: "患者背景", retired: false },
          { oid: "IE", name: "適格性確認", retired: true },
        ],
      },
      RAND: { name: { ja: "割付", en: "" }, forms: [{ oid: "VS", name: "バイタルサイン", retired: false }] },
    },
    codelists: {
      "CL.ECOG": {
        data_type: "integer",
        items: [
          { code: "0", decode: { ja: "0: 無症状", en: "" } },
          { code: "1", decode: { ja: "1: 軽度の症状", en: "" } },
          { code: "2", decode: { ja: "2: 歩行可能", en: "" } },
        ],
      },
    },
    checks: {},
  },
  ...over,
})

const props = (edit: SpecEditProps | null = editProps()): Props => ({
  study: { id: 1, oid: "EX-001" },
  version: {
    label: "r2",
    kind: "下書き",
    created_at: "2026-12-12 10:00",
    created_by: "dm",
    channel: "画面",
    change_reason: "x",
    source_documents: "",
    based_on: "r1",
    json_sha256: "abc",
    warnings: [],
  },
  changes_title: "差分",
  has_base: true,
  viewer,
  elements: { rows: [], counts: { unreviewed: 0, approved: 0, rejected: 0 }, human: [] },
  review: null,
  open_element: null,
  deploy: null,
  edit,
  urls: {
    export: "/export",
    versions: "/versions",
    preview: "/studies/1/versions/r2/preview",
    crf_spec: "/crf_spec",
    crf_sample: "/crf",
  },
  crf_forms: { blank: [], cdash: [] },
})

const show = (p: Props = props()) =>
  render(
    <MantineProvider env="test">
      <ModalsProvider>
        <StudyVersionsShow {...p} />
      </ModalsProvider>
    </MantineProvider>,
  )

const stored = () => JSON.parse(window.localStorage.getItem(KEY) ?? "null")
const type = (testId: string, value: string) => fireEvent.change(screen.getByTestId(testId), { target: { value } })

beforeEach(() => {
  window.history.replaceState(null, "", "/studies/1/versions/r2#forms")
  window.localStorage.clear()
  post.mockReset()
})
afterEach(() => vi.unstubAllGlobals())

describe("直しの作り方", () => {
  it("今の値と変わった属性だけ。英語は任意、ヘルプは空で消す、範囲は両方空で外す", () => {
    expect(textEdit({ ja: "体重", en: "Weight" }, { ja: " 体重 ", en: "Weight" })).toBeUndefined()
    expect(textEdit({ ja: "体重", en: "Weight" }, { ja: "体重（kg）", en: "" })).toEqual({ ja: "体重（kg）", en: "" })
    expect(textEdit({ ja: "注意", en: "" }, { ja: "", en: "" }, true)).toBeNull()
    expect(textEdit(null, { ja: "", en: "" }, true)).toBeUndefined()
    expect(rangeEdit({ min: 20, max: 250 }, { min: 20, max: 250 })).toBeUndefined()
    expect(rangeEdit({ min: 20, max: 250 }, { min: 25, max: "" })).toEqual({ min: 25 })
    expect(rangeEdit({ min: 20, max: 250 }, { min: "", max: "" })).toBeNull()
    expect(rangeEdit(null, { min: "", max: "" })).toBeUndefined()
  })
})

describe("行の「編集」と右のパネル", () => {
  it("編集の値がなければ（最新でない・権限がない）「編集」を出さない", () => {
    show(props(null))
    expect(screen.queryByTestId("edit-item:VS.WEIGHT")).toBeNull()
    expect(screen.queryByTestId("edit-bar")).toBeNull()
  })

  it("項目を直して「編集中に入れる」と、変わった属性だけをブラウザに残し、帯と「編集中」の印を出す", () => {
    show()
    act(() => fireEvent.click(screen.getByTestId("edit-item:VS.WEIGHT")))
    expect(screen.getByTestId("edit-put")).toHaveProperty("disabled", true) // 変わっていない
    type("edit-label-ja", "体重（kg）")
    type("edit-range-min", "25")
    act(() => fireEvent.click(screen.getByTestId("edit-required")))
    act(() => fireEvent.click(screen.getByTestId("edit-put")))
    expect(stored()).toEqual({
      revision: 2,
      edits: { "item:VS.WEIGHT": { label: { ja: "体重（kg）", en: "Weight" }, range: { min: 25, max: 250 }, required: true } },
    })
    expect(screen.getByTestId("pending-item:VS.WEIGHT")).toBeTruthy()
    expect(screen.getByTestId("edit-bar").textContent).toContain("study_build.edit.bar")

    // もう一度開くと、ためた直しが欄に入っている。「この要素の編集を外す」で消す
    act(() => fireEvent.click(screen.getByTestId("edit-item:VS.WEIGHT")))
    expect(screen.getByTestId("edit-label-ja")).toHaveProperty("value", "体重（kg）")
    act(() => fireEvent.click(screen.getByTestId("edit-remove")))
    expect(stored()).toBeNull()
    expect(screen.queryByTestId("edit-bar")).toBeNull()
  })

  it("日付の項目だけにカットオフの基準の日付のチェックを出し、外すと直しに入れる（対応する項目も外れると書く。DS-12 決定 24）", () => {
    show()
    act(() => fireEvent.click(screen.getByTestId("edit-item:VS.WEIGHT")))
    expect(screen.queryByTestId("edit-cutoff-date")).toBeNull()
    act(() => fireEvent.click(screen.getByTestId("edit-item:VS.VSDAT")))
    const box = screen.getByTestId("edit-cutoff-date")
    expect(box).toHaveProperty("checked", true)
    expect(screen.getByText("study_build.edit.cutoff_items")).toBeTruthy()
    act(() => fireEvent.click(box))
    expect(screen.getByText("study_build.edit.cutoff_hint")).toBeTruthy()
    act(() => fireEvent.click(screen.getByTestId("edit-put")))
    expect(stored()).toEqual({ revision: 2, edits: { "item:VS.VSDAT": { cutoff_date: false } } })
  })

  it("入れられない値では「編集中に入れる」を押せない（日本語のラベルが空・最小が最大より大きい・選択肢のコード）", () => {
    show()
    act(() => fireEvent.click(screen.getByTestId("edit-item:VS.WEIGHT")))
    type("edit-label-ja", " ")
    expect(screen.getByTestId("edit-put")).toHaveProperty("disabled", true)
    type("edit-label-ja", "体重")
    type("edit-range-min", "300")
    expect(screen.getByTestId("edit-put")).toHaveProperty("disabled", true)
    expect(screen.getByText("study_build.edit.field_errors.range_order")).toBeTruthy()
  })

  it("コードリストの選択肢は ↑↓ で並べ替えるだけ（足す・消すの欄はない）。元の並びに戻すと直しにしない", () => {
    window.history.replaceState(null, "", "/studies/1/versions/r2#codelists")
    show()
    expect(screen.queryByTestId("edit-codelist:CL.ARM")).toBeNull() // 割付の群のコードリストは自動（randomization.arms）で直せない
    act(() => fireEvent.click(screen.getByTestId("edit-codelist:CL.ECOG")))
    const codes = () => screen.getAllByTestId(/^edit-choice-/).map((el) => el.dataset.testid?.replace("edit-choice-", ""))
    expect(codes()).toEqual(["0", "1", "2"])
    expect(screen.queryByTestId("edit-add-row")).toBeNull()
    expect(screen.getByTestId("edit-up-0")).toHaveProperty("disabled", true)
    expect(screen.getByTestId("edit-down-2")).toHaveProperty("disabled", true)
    act(() => fireEvent.click(screen.getByTestId("edit-down-0")))
    expect(codes()).toEqual(["1", "0", "2"])
    act(() => fireEvent.click(screen.getByTestId("edit-up-0")))
    expect(codes()).toEqual(["0", "1", "2"])
    expect(screen.getByTestId("edit-put")).toHaveProperty("disabled", true) // 元の並びに戻った
    act(() => fireEvent.click(screen.getByTestId("edit-up-2")))
    type("edit-decode-2-en", "Ambulatory")
    act(() => fireEvent.click(screen.getByTestId("edit-put")))
    expect(stored().edits).toEqual({
      "codelist:CL.ECOG": { decodes: { "2": { ja: "2: 歩行可能", en: "Ambulatory" } }, order: ["0", "2", "1"] },
    })
    // 開き直すと、ためた並びで出す
    act(() => fireEvent.click(screen.getByTestId("edit-codelist:CL.ECOG")))
    expect(codes()).toEqual(["0", "2", "1"])
  })

  it("Visit のフォームは ↑↓ で並べ替えるだけ（使用終了の印も出す）。元の並びに戻すと直しにしない。名称を直さなければ並びだけを入れる（2026-12-18）", () => {
    window.history.replaceState(null, "", "/studies/1/versions/r2#overview")
    show()
    act(() => fireEvent.click(screen.getByTestId("edit-event:SCR")))
    const forms = () => screen.getAllByTestId(/^edit-form-(?!up-|down-)/).map((el) => el.dataset.testid?.replace("edit-form-", ""))
    expect(forms()).toEqual(["IC", "DM", "IE"])
    expect(screen.getByTestId("edit-form-IE").textContent).toContain("study_build.edit.forms_order_retired")
    expect(screen.getByTestId("edit-form-DM").textContent).not.toContain("study_build.edit.forms_order_retired")
    expect(screen.getByTestId("edit-form-up-IC")).toHaveProperty("disabled", true)
    expect(screen.getByTestId("edit-form-down-IE")).toHaveProperty("disabled", true)
    act(() => fireEvent.click(screen.getByTestId("edit-form-down-DM")))
    expect(forms()).toEqual(["IC", "IE", "DM"])
    act(() => fireEvent.click(screen.getByTestId("edit-form-up-DM")))
    expect(forms()).toEqual(["IC", "DM", "IE"])
    expect(screen.getByTestId("edit-put")).toHaveProperty("disabled", true) // 元の並びに戻った
    act(() => fireEvent.click(screen.getByTestId("edit-form-up-IE")))
    act(() => fireEvent.click(screen.getByTestId("edit-put")))
    expect(stored().edits).toEqual({ "event:SCR": { forms: ["IC", "IE", "DM"] } })
    // 開き直すと、ためた並びで出す
    act(() => fireEvent.click(screen.getByTestId("edit-event:SCR")))
    expect(forms()).toEqual(["IC", "IE", "DM"])
    // Visit × フォームの表の Visit の列の見出しからも同じパネルを開ける（「編集中」の印も見出しに出す。2026-12-18）
    expect(screen.getByTestId("pending-matrix-event:SCR")).toBeTruthy()
    act(() => fireEvent.click(screen.getByTestId("edit-matrix-event:SCR")))
    expect(screen.getByTestId("edit-panel").textContent).toContain("event:SCR")
    expect(forms()).toEqual(["IC", "IE", "DM"])
    // フォームが 1 つの Visit は並べ替えの欄を出さない
    act(() => fireEvent.click(screen.getByTestId("edit-matrix-event:RAND")))
    expect(screen.getByTestId("edit-panel").textContent).toContain("event:RAND")
    expect(screen.queryByTestId("edit-forms-order")).toBeNull()
  })
})

describe("ブラウザに残した「編集中」", () => {
  it("別の改訂を基にした直しは古い: 確かめさせず、「編集」も出さない。取り消すと消える", async () => {
    window.localStorage.setItem(KEY, JSON.stringify({ revision: 1, edits: { "event:SCR": { name: { ja: "スクリーニング期", en: "" } } } }))
    show()
    expect(screen.getByTestId("edit-bar").textContent).toContain("study_build.edit.bar_stale")
    expect(screen.queryByTestId("edit-check")).toBeNull()
    expect(screen.queryByTestId("edit-item:VS.WEIGHT")).toBeNull()
    act(() => fireEvent.click(screen.getByTestId("edit-discard")))
    act(() => fireEvent.click(screen.getByTestId("edit-discard-ok")))
    await waitFor(() => expect(screen.queryByTestId("edit-bar")).toBeNull())
    expect(stored()).toBeNull()
  })

  it("適用した後の画面（applied_from が基準の改訂）では消す", () => {
    window.localStorage.setItem(KEY, JSON.stringify({ revision: 2, edits: { "event:SCR": { name: { ja: "スクリーニング期", en: "" } } } }))
    show(props(editProps({ revision: 3, applied_from: 2 })))
    expect(screen.queryByTestId("edit-bar")).toBeNull()
    expect(stored()).toBeNull()
  })
})

describe("「変更を確かめる」の窓", () => {
  const edits = { "item:VS.WEIGHT": { label: { ja: "体重（kg）", en: "Weight" } } }
  const preview: EditPreview = {
    ok: true,
    applicable: true,
    no_change: false,
    from: "r2",
    to: "r3",
    unreviewed: 1,
    digest: "sha256:abc",
    errors: [],
    warnings: {
      new: [{ path: "forms/VS", message: "増えた警告の例" }],
      existing: [{ path: "forms/AE", message: "前からある警告の例" }],
      base: true,
    },
    changes: [
      {
        key: "item:VS.WEIGHT",
        kind: "項目",
        op: "change",
        op_label: "変更",
        name: "WEIGHT 体重（kg）",
        migration: "そのまま",
        breaking: false,
        notes: [],
        details: [{ attr: "ラベル", expression: false, before: "体重", after: "体重（kg）" }],
      },
    ],
  }

  const fetchReturning = (status: number, body: unknown) =>
    vi.fn(async () => new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } }))

  it("plan の差分・警告・未レビューを出し、変更理由 5 文字以上で適用を送る（JSON の直し・digest・開いていたタブ、画面は作り直す）", async () => {
    window.localStorage.setItem(KEY, JSON.stringify({ revision: 2, edits }))
    const fetch = fetchReturning(200, preview)
    vi.stubGlobal("fetch", fetch)
    show()
    act(() => fireEvent.click(screen.getByTestId("edit-check")))
    await screen.findByTestId("edit-confirm")
    expect(fetch).toHaveBeenCalledWith(
      "/studies/1/versions/r2/edit/plan",
      expect.objectContaining({ method: "POST", body: JSON.stringify({ edits }) }),
    )
    expect(screen.getByTestId("spec-change-item:VS.WEIGHT")).toBeTruthy()
    expect(screen.getByTestId("edit-confirm-unreviewed")).toBeTruthy()
    // 差分を警告より上に出す。増えた警告は開いて出し、前からある警告は閉じてまとめる（押すと開く）
    const confirm = screen.getByTestId("edit-confirm")
    const order = [screen.getByTestId("spec-change-item:VS.WEIGHT"), screen.getByTestId("spec-warnings")].map((el) =>
      Array.from(confirm.querySelectorAll("*")).indexOf(el),
    )
    expect(order[0]).toBeLessThan(order[1])
    expect(screen.getByTestId("spec-warnings").textContent).toContain("増えた警告の例")
    expect(screen.getByTestId("spec-warnings").textContent).not.toContain("前からある警告の例")
    const toggle = screen.getByTestId("spec-warnings-existing-toggle")
    expect(toggle.getAttribute("aria-expanded")).toBe("false")
    act(() => fireEvent.click(toggle))
    expect(toggle.getAttribute("aria-expanded")).toBe("true")
    expect(screen.getByText("前からある警告の例")).toBeTruthy()

    expect(screen.getByTestId("edit-confirm-apply")).toHaveProperty("disabled", true)
    type("edit-confirm-reason", "直す")
    expect(screen.getByTestId("edit-confirm-apply")).toHaveProperty("disabled", true)
    type("edit-confirm-reason", "体重のラベルを直す")
    act(() => fireEvent.click(screen.getByTestId("edit-confirm-apply")))
    expect(post).toHaveBeenCalledWith(
      "/studies/1/versions/r2/edit",
      { edits: JSON.stringify(edits), change_reason: "体重のラベルを直す", digest: "sha256:abc", tab: "forms" },
      expect.objectContaining({ preserveState: false }),
    )
  })

  it("エラーがあれば適用できない。確かめられなければサーバの文を出す", async () => {
    window.localStorage.setItem(KEY, JSON.stringify({ revision: 2, edits }))
    vi.stubGlobal("fetch", fetchReturning(200, { ...preview, applicable: false, errors: [{ path: "forms/VS", message: "エラーの例" }] }))
    const view = show()
    act(() => fireEvent.click(screen.getByTestId("edit-check")))
    await screen.findByText("エラーの例")
    type("edit-confirm-reason", "体重のラベルを直す")
    expect(screen.getByTestId("edit-confirm-apply")).toHaveProperty("disabled", true)
    view.unmount()

    vi.stubGlobal("fetch", fetchReturning(422, { ok: false, message: "最新の改訂 r3 で行います。" }))
    show()
    act(() => fireEvent.click(screen.getByTestId("edit-check")))
    expect((await screen.findByTestId("edit-confirm-failure")).textContent).toBe("最新の改訂 r3 で行います。")
  })
})
