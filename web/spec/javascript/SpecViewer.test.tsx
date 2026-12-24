// spec のビューアー（DS-03 決定 7）を jsdom で描画する: 版の詳細のタブ（# に残し、# のタブで開く。Inertia の履歴の状態は残す）、
// フォームの項目の表（式は読める形と元の式）、Visit × フォームの表（使用終了は ×）、変更点（属性の前と後、既存データに影響する変更）。
// Inertia はテストの代わりのものに置き換える（文言はキーのまま出る。置き換えを確かめる症例情報の長さの文だけ messages に入れる）
import { MantineProvider } from "@mantine/core"
import { act, fireEvent, render, screen, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"

const { messages } = vi.hoisted(() => ({
  messages: { study_build: { viewer: { subjects: { length: "長さ %{n} バイト" } } } } as Record<string, unknown>,
}))

vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: { messages, errors: {} } }),
  router: { post: vi.fn(), visit: vi.fn(), on: () => () => undefined },
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
  useForm: <T,>(initial: T) => ({ data: initial, processing: false, errors: {}, setData: vi.fn(), post: vi.fn() }),
}))

import StudyVersionsShow, { tabFromHash } from "@/pages/StudyVersions/Show"
import type { ElementList, SpecView } from "@/types/spec_view"
import { TEXT_JA } from "./textMessages"

Object.assign(messages, TEXT_JA) // 区切りと括弧

type Props = Parameters<typeof StudyVersionsShow>[0]

const item = (over: Partial<SpecView["forms"][number]["groups"][number]["items"][number]>) => ({
  oid: "AGE",
  key: "DM.AGE",
  label: "年齢",
  data_type: "整数",
  length: null,
  digits: null,
  codelist: null,
  unit: "歳",
  range: null,
  required: false,
  control: "自動",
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
    protocol: "EX-001 第 1.0 版",
    protocol_title: null,
    regulatory_category: "治験（GCP）",
    blinding: "二重盲検",
    languages: "ja, en",
    retention_years: 25,
  },
  events: [
    {
      oid: "SCR",
      name: "スクリーニング",
      type: "予定",
      visitnum: 1,
      window: null,
      repeating: null,
      retired: null,
      forms: [{ oid: "DM", retired: null }],
    },
    {
      oid: "W4",
      name: "4 週目",
      type: "予定",
      visitnum: 3,
      window: "Day 29",
      repeating: null,
      retired: null,
      forms: [{ oid: "VS", retired: "プロトコル改訂で廃止" }],
    },
  ],
  forms: [
    {
      oid: "DM",
      name: "患者背景",
      instructions: null,
      sdv: false,
      retired: null,
      origin: null,
      source: null,
      visits: ["スクリーニング"],
      datasets: ["DM", "DMR1"],
      common: [
        { name: "STUDYID", label: "試験 ID", data_type: "文字", length: 6, codelist: null, source: "試験の OID（EX-001）", rand: false },
        { name: "VISITNUM", label: "Visit 番号", data_type: "数値", length: 8, codelist: null, source: "spec の Visit の visitnum", rand: false },
        {
          name: "NOTDONE",
          label: "未実施の項目",
          data_type: "文字",
          length: null,
          length_text: "長さ 14 バイト（DM）・6 バイト（DMR1）",
          codelist: null,
          source: "未実施にした項目の OID（カンマ区切り）",
          rand: false,
        },
      ],
      groups: [
        {
          oid: "DM_MAIN",
          label: null,
          repeating: false,
          summary: null,
          summary_default: true,
          items: [
            item({
              derivation: { raw: "age(DM.BRTHDAT, IC.DSSTDAT)", text: "「同意取得日」 の時点の満年齢（生年月日 「生年月日」）" },
              origin: "ai",
            }),
          ],
        },
      ],
    },
    {
      oid: "VS",
      name: "バイタルサイン",
      instructions: null,
      sdv: false,
      retired: null,
      origin: null,
      source: null,
      visits: ["4 週目"],
      datasets: ["VS"],
      common: [],
      groups: [
        {
          oid: "VS_MAIN",
          label: null,
          repeating: false,
          summary: null,
          summary_default: true,
          items: [
            item({ oid: "SYSBP", key: "VS.SYSBP", label: "収縮期血圧" }),
            item({ oid: "VSDAT", key: "VS.VSDAT", label: "測定日", cutoff: { kind: "date", detail: null } }),
            item({ oid: "VSENDAT", key: "VS.VSENDAT", label: "終了日", cutoff: { kind: "end", detail: "カットオフより後なら空にして継続中の印" } }),
          ],
        },
      ],
    },
  ],
  codelists: [
    {
      oid: "CL.NY",
      name: "はい/いいえ",
      data_type: "text",
      ct: "",
      used_by: ["IE.IEYN"],
      auto: false,
      items: [{ code: "Y", decode: "はい", retired: null }],
    },
    {
      oid: "CL.SEX",
      name: "性別",
      data_type: "integer",
      ct: "C66731",
      used_by: ["DM.SEX"],
      auto: false,
      items: [
        { code: "1", decode: "男", retired: null },
        { code: "2", decode: "女", retired: null },
      ],
    },
    {
      oid: "CL.ARM",
      name: "割付群",
      data_type: "text",
      ct: "",
      used_by: ["SUBJECTS.ARMCD"],
      auto: true,
      items: [
        { code: "A", decode: "XY-123 群", retired: null },
        { code: "B", decode: "プラセボ群", retired: null },
      ],
    },
  ],
  subjects: [
    { name: "STUDYID", label: "試験 ID", data_type: "文字", length: null, codelist: null, source: "試験の OID（EX-001）", rand: false },
    { name: "TRTEDT", label: "治療終了日", data_type: "文字", length: 10, codelist: null, source: "治療終了のフォームの項目 EOT.EOTDAT", rand: false },
    {
      name: "ARMCD",
      label: "群のコード（キーオープン）",
      data_type: "文字",
      length: null,
      codelist: { oid: "CL.ARM", name: "割付群" },
      source: "割り付けた群のコード",
      rand: true,
    },
  ],
  checks: [],
  changes: [
    {
      key: "item:DM.AGE",
      kind: "項目",
      op: "change",
      op_label: "変更",
      name: "DM.AGE 年齢",
      migration: "再チェック",
      breaking: false,
      notes: [],
      details: [
        { attr: "ラベル", expression: false, before: "年齢（同意取得時）", after: "年齢" },
        {
          attr: "自動計算",
          expression: true,
          before: { raw: "age(A, B)", text: "前の読める形" },
          after: { raw: "age(A, B) + 1", text: "後の読める形" },
        },
      ],
    },
    {
      key: "check:EC.VS.002",
      kind: "チェック",
      op: "remove",
      op_label: "削除",
      name: "EC.VS.002",
      migration: "不可",
      breaking: true,
      notes: [],
      details: [],
    },
  ],
}

const props = (over: Partial<Props> = {}): Props => ({
  study: { id: 1, oid: "EX-001" },
  version: {
    label: "r2",
    kind: "下書き",
    created_at: "2026-12-12 10:00",
    created_by: "dm",
    channel: "画面",
    change_reason: "年齢の計算",
    source_documents: "",
    based_on: "r1",
    json_sha256: "abc",
    warnings: [],
  },
  changes_title: "前の改訂（r1）との差分",
  has_base: true,
  viewer,
  elements: { rows: [], counts: { unreviewed: 0, approved: 0, rejected: 0 }, human: [] },
  review: null,
  open_element: null,
  deploy: null,
  edit: null,
  urls: {
    export: "/export",
    versions: "/versions",
    preview: "/studies/1/versions/r2/preview",
    crf_spec: "/crf_spec",
    crf_sample: "/crf",
  },
  crf_forms: { blank: [], cdash: [] },
  ...over,
})

const show = (p: Props = props()) =>
  render(
    <MantineProvider env="test">
      <StudyVersionsShow {...p} />
    </MantineProvider>,
  )

const openTab = (key: string) => act(() => fireEvent.click(screen.getByTestId(`viewer-tab-${key}`)))

beforeEach(() => window.history.replaceState({ inertia: "page" }, "", "/studies/1/versions/r2"))

describe("版の詳細のタブ", () => {
  it("# のタブの名前を読む（知らない名前は版の情報）", () => {
    expect(tabFromHash("#forms")).toBe("forms")
    expect(tabFromHash("changes")).toBe("changes")
    expect(tabFromHash("#nothing")).toBe("info")
    expect(tabFromHash("")).toBe("info")
  })

  it("最初は版の情報。タブを開くと # に残し、Inertia の履歴の状態は消さない", () => {
    show()
    expect(screen.getByText("年齢の計算")).toBeTruthy()
    openTab("changes")
    expect(window.location.hash).toBe("#changes")
    expect(window.history.state).toEqual({ inertia: "page" })
    expect(screen.queryByText("年齢の計算")).toBeNull() // 開いていないタブは描画しない
  })

  it("# のタブで開く（再読み込み・リンク）", () => {
    window.history.replaceState(null, "", "/studies/1/versions/r2#overview")
    show()
    expect(screen.getByTestId("spec-matrix")).toBeTruthy()
  })
})

const elementList: ElementList = {
  rows: [
    {
      key: "check:EC.AE.009",
      group: "AE 有害事象",
      name: "EC.AE.009 重篤の確認",
      kind: "チェック",
      op: "add",
      op_label: "追加",
      changed: "r2 で demo.dm が MCP で追加",
      state: "unreviewed",
      state_label: "未レビュー",
      decided: null,
      comment: null,
      rejected_in: null,
      reverted: null,
      link: null,
      history: false,
      authors: "demo.dm",
      own: false,
      library_match: false,
      shape: "add",
      rows: [],
      all: [],
    },
  ],
  counts: { unreviewed: 1, approved: 0, rejected: 0 },
  human: [
    {
      key: "item:DM.AGE",
      group: "DM 患者背景",
      name: "AGE 年齢",
      kind: "項目",
      op: "create",
      op_label: "作成",
      changed: "r1 で demo.dm が画面で作成",
    },
  ],
}

const deploy = { hint: "UAT に展開", submit: "r2 を UAT に展開する", url: "/deploy", blocked: null }

describe("AI の変更とレビュー", () => {
  it("未レビューの数をタブに出し、開いた要素があればそのタブの右のパネルで開く。?tab・?element は # に直す", () => {
    window.history.replaceState(null, "", "/studies/1/versions/r2?tab=elements&element=check%3AEC.AE.009")
    show(props({ elements: elementList, open_element: "check:EC.AE.009" }))
    expect(screen.getByTestId("viewer-tab-elements").textContent).toContain("1")
    expect(screen.getByTestId("review-panel").getAttribute("data-element")).toBe("check:EC.AE.009")
    expect(window.location.search).toBe("")
    expect(window.location.hash).toBe("#elements")
    // 人の要素は件数だけ（開くと一覧）
    expect(screen.getByTestId("human-elements").getAttribute("aria-expanded")).toBe("false")
    act(() => fireEvent.click(screen.getByTestId("human-elements")))
    expect(screen.getByText("AGE 年齢")).toBeTruthy()
  })

  it("未レビューの要素があれば UAT に展開できない（理由を出す）", () => {
    show(props({ deploy: { ...deploy, blocked: "未レビューが 1 件" } }))
    expect(screen.getByTestId("deploy-blocked").textContent).toBe("未レビューが 1 件")
    expect((screen.getByTestId("deploy-submit") as HTMLButtonElement).disabled).toBe(true)
  })

  it("未レビューがなければ展開できる", () => {
    show(props({ deploy }))
    expect(screen.queryByTestId("deploy-blocked")).toBeNull()
    expect((screen.getByTestId("deploy-submit") as HTMLButtonElement).disabled).toBe(false)
  })
})

describe("ビューアーの中身", () => {
  it("フォーム: 選んだフォームの項目を出し、式は読める形と元の式を並べる。SDTM の列とドメインは出さない（2026-12-13 のユーザーの指示）", () => {
    show()
    openTab("forms")
    const heads = Array.from(screen.getByTestId("spec-items").querySelectorAll("th")).map((th) => th.textContent)
    expect(heads).toEqual([
      "No",
      "study_build.viewer.item",
      "study_build.viewer.data_type",
      "study_build.viewer.show_if・study_build.viewer.derivation",
    ])
    expect(screen.getByTestId("spec-form").textContent).not.toContain("study_build.viewer.domains")
    const row = screen.getByTestId("spec-item-DM.AGE")
    expect(within(row).getByText("study_build.viewer.ai_exposure: そのまま")).toBeTruthy() // AI への提供は項目の欄に
    expect(within(row).getByText("「同意取得日」 の時点の満年齢（生年月日 「生年月日」）")).toBeTruthy()
    expect(within(row).getByText("age(DM.BRTHDAT, IC.DSSTDAT)")).toBeTruthy()
    expect(within(row).getByText("study_build.viewer.origin_ai")).toBeTruthy()
    expect(screen.queryByTestId("spec-item-VS.SYSBP")).toBeNull()
    act(() => fireEvent.click(screen.getByTestId("spec-form-VS")))
    expect(screen.getByTestId("spec-item-VS.SYSBP")).toBeTruthy()
    expect(screen.queryByTestId("spec-item-DM.AGE")).toBeNull()
    // カットオフの印（DS-12 決定 24）: 基準の日付と終了の日付。説明があれば印の下に出す
    expect(screen.queryByTestId("spec-cutoff-VS.SYSBP")).toBeNull()
    expect(screen.getByTestId("spec-cutoff-VS.VSDAT").textContent).toBe("study_build.viewer.cutoff_date")
    expect(screen.queryByTestId("spec-cutoff-detail-VS.VSDAT")).toBeNull()
    expect(screen.getByTestId("spec-cutoff-VS.VSENDAT").textContent).toBe("study_build.viewer.cutoff_end")
    expect(screen.getByTestId("spec-cutoff-detail-VS.VSENDAT").textContent).toBe("カットオフより後なら空にして継続中の印")
  })

  it("概要: Visit × フォームの表で、使うものは ●、その Visit だけ使用終了は ×", () => {
    show()
    openTab("overview")
    const matrix = screen.getByTestId("spec-matrix")
    const rows = within(matrix).getAllByRole("row")
    const dm = rows.find((r) => r.textContent?.includes("患者背景"))!
    const vs = rows.find((r) => r.textContent?.includes("バイタルサイン"))!
    expect(
      within(dm)
        .getAllByRole("cell")
        .map((c) => c.textContent),
    ).toEqual(["DM 患者背景", "●", ""])
    expect(
      within(vs)
        .getAllByRole("cell")
        .map((c) => c.textContent),
    ).toEqual(["VS バイタルサイン", "", "×"])
  })

  it("変更点: 属性の前と後（式は読める形と元の式）と、既存データに影響する変更の印", () => {
    show()
    openTab("changes")
    const age = screen.getByTestId("spec-change-item:DM.AGE")
    expect(within(age).getByText("年齢（同意取得時）")).toBeTruthy()
    expect(within(age).getByText("後の読める形")).toBeTruthy()
    expect(within(age).getByText("age(A, B) + 1")).toBeTruthy()
    const removed = screen.getByTestId("spec-change-check:EC.VS.002")
    expect(removed.textContent).toContain("study_build.changes.breaking")
    expect(screen.getByTestId("viewer-tab-changes").textContent).toContain("2")
  })

  it("コードリスト: コードと表示の 2 列だけを出す（SDTM の値の列は出さない。2026-12-13 のユーザーの決定）", () => {
    show()
    openTab("codelists")
    const sex = screen.getByTestId("spec-codelist-CL.SEX")
    const heads = Array.from(sex.querySelectorAll("th")).map((th) => th.textContent)
    expect(heads).toEqual(["study_build.viewer.code", "study_build.viewer.decode"])
    expect(within(sex).getByText("男")).toBeTruthy()
  })

  it("症例（SUBJECTS）: フォームの一覧の上の枠の「症例情報」で、出力の症例の表の列と値の出どころをフォームの項目の表と同じ形で出す（2026-12-17 のユーザーの要望）", () => {
    show()
    openTab("forms")
    const box = screen.getByTestId("spec-subjects-box")
    // フォームの一覧の枠の上（同じ列の前）。フォームと同じく名前と OID（症例情報・SUBJECTS）
    expect(box.compareDocumentPosition(screen.getByTestId("spec-form-DM")) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    expect(screen.getByTestId("spec-subjects-nav").textContent).toBe("study_build.viewer.subjects.form_nameSUBJECTS")
    expect(screen.queryByTestId("spec-subjects")).toBeNull()
    act(() => fireEvent.click(screen.getByTestId("spec-subjects-nav")))
    expect(screen.queryByTestId("spec-form")).toBeNull()
    expect(screen.getByTestId("spec-subjects").querySelector("h3")?.textContent).toBe("SUBJECTS study_build.viewer.subjects.form_name")
    const heads = Array.from(screen.getByTestId("spec-subject-items").querySelectorAll("th")).map((th) => th.textContent)
    expect(heads).toEqual(["No", "study_build.viewer.item", "study_build.viewer.data_type", "study_build.viewer.subjects.source"])
    const cells = (name: string) =>
      within(screen.getByTestId(`spec-subject-${name}`))
        .getAllByRole("cell")
        .map((c) => c.textContent)
    expect(cells("STUDYID")).toEqual(["1", "試験 IDSTUDYID", "文字study_build.viewer.subjects.length_auto", "試験の OID（EX-001）"])
    expect(cells("TRTEDT")).toEqual(["2", "治療終了日TRTEDT", "文字長さ 10 バイト", "治療終了のフォームの項目 EOT.EOTDAT"])
    expect(cells("ARMCD")).toEqual([
      "3",
      "群のコード（キーオープン）ARMCDstudy_build.viewer.subjects.rand",
      "文字CL.ARM 割付群study_build.viewer.subjects.length_auto",
      "割り付けた群のコード",
    ])
    expect(screen.getByTestId("spec-subjects-rand-note")).toBeTruthy()
    act(() => fireEvent.click(screen.getByTestId("spec-form-VS")))
    expect(screen.queryByTestId("spec-subjects")).toBeNull()
    expect(screen.getByTestId("spec-item-VS.SYSBP")).toBeTruthy()
  })

  it("フォームの共通の列: 項目の上に、既定は閉じた枠で出し、開くと出力が自動で付ける列を症例情報と同じ形で出す（2026-12-17 のユーザーの決定）", () => {
    show()
    openTab("forms")
    const common = screen.getByTestId("spec-common")
    // 項目の表の前（フォームの見出しの後）
    expect(common.compareDocumentPosition(screen.getByTestId("spec-items")) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    const toggle = screen.getByTestId("spec-common-toggle")
    expect(toggle.textContent).toBe("study_build.viewer.common.titlestudy_build.viewer.common.count")
    // 既定は閉じる（たたんでいる間は見えない。割付の欄と同じ確かめ）
    const hidden = () => screen.getByTestId("spec-common-items").closest("[aria-hidden='true']") !== null
    expect(toggle.getAttribute("aria-expanded")).toBe("false")
    expect(hidden()).toBe(true)
    act(() => fireEvent.click(toggle))
    expect(toggle.getAttribute("aria-expanded")).toBe("true")
    expect(hidden()).toBe(false)
    expect(within(common).getByText("study_build.viewer.common.intro")).toBeTruthy()
    const heads = Array.from(screen.getByTestId("spec-common-items").querySelectorAll("th")).map((th) => th.textContent)
    expect(heads).toEqual(["No", "study_build.viewer.item", "study_build.viewer.data_type", "study_build.viewer.subjects.source"])
    const cells = (name: string) =>
      within(screen.getByTestId(`spec-common-${name}`))
        .getAllByRole("cell", { hidden: true })
        .map((c) => c.textContent)
    expect(cells("STUDYID")).toEqual(["1", "試験 IDSTUDYID", "文字長さ 6 バイト", "試験の OID（EX-001）"])
    expect(cells("VISITNUM")).toEqual(["2", "Visit 番号VISITNUM", "数値長さ 8 バイト", "spec の Visit の visitnum"])
    // データセットで長さが違う列は長さの文
    expect(cells("NOTDONE")).toEqual(["3", "未実施の項目NOTDONE", "文字長さ 14 バイト（DM）・6 バイト（DMR1）", "未実施にした項目の OID（カンマ区切り）"])
    // 閉じる。共通の列がなければ出さない
    act(() => fireEvent.click(toggle))
    expect(toggle.getAttribute("aria-expanded")).toBe("false")
    expect(hidden()).toBe(true)
    act(() => fireEvent.click(screen.getByTestId("spec-form-VS")))
    expect(screen.queryByTestId("spec-common")).toBeNull()
  })

  it("症例（SUBJECTS）: 割付の列がなければ割付の注意を出さない", () => {
    show(props({ viewer: { ...viewer, subjects: viewer.subjects.filter((c) => !c.rand) } }))
    openTab("forms")
    act(() => fireEvent.click(screen.getByTestId("spec-subjects-nav")))
    expect(screen.getByTestId("spec-subject-STUDYID")).toBeTruthy()
    expect(screen.queryByTestId("spec-subjects-rand-note")).toBeNull()
  })

  it("コードリスト: 割付の群のコードリスト（CL.ARM）は最後に自動の印を出す（2026-12-17 のユーザーの決定）", () => {
    show()
    openTab("codelists")
    const arm = screen.getByTestId("spec-codelist-CL.ARM")
    expect(within(arm).getByText("XY-123 群")).toBeTruthy()
    expect(screen.getByTestId("spec-codelist-auto-CL.ARM").textContent).toBe("study_build.viewer.auto_codelist")
    expect(screen.queryByTestId("spec-codelist-auto-CL.SEX")).toBeNull()
  })

  it("変更点: 最初の改訂は比べる前の改訂がないと出す", () => {
    show(props({ has_base: false, viewer: { ...viewer, changes: [] } }))
    openTab("changes")
    expect(screen.getByText("study_build.viewer.no_base")).toBeTruthy()
  })
})
