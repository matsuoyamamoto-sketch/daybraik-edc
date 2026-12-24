// spec のビューアーの値（DS-03 決定 7。サーバの StudyBuild::SpecView#props と同じ形）

// 式: 元の式（raw）と読める形（text。読めなければ null）
export type Expression = { raw: string; text: string | null }

type SpecStudy = {
  name: string | null
  phase: string | null
  protocol: string
  protocol_title: string | null
  regulatory_category: string
  blinding: string
  languages: string
  retention_years: number | null
}

type SpecEvent = {
  oid: string
  name: string | null
  type: string
  visitnum: number | null
  window: string | null
  repeating: string | null
  retired: string | null
  forms: { oid: string; retired: string | null }[]
}

export type SpecItem = {
  oid: string
  key: string
  label: string | null
  data_type: string
  length: number | null
  digits: number | null
  codelist: { oid: string; name: string | null } | null
  unit: string | null
  range: string | null
  required: boolean
  control: string
  show_if: Expression | null
  derivation: Expression | null
  help: string | null
  identifiable: boolean
  ai_exposure: string
  cdash: string | null
  sdv: boolean
  retired: string | null
  origin: string | null
  source: string | null
  cutoff: { kind: "date" | "end"; detail: string | null } | null
}

export type SpecForm = {
  oid: string
  name: string | null
  instructions: string | null
  sdv: boolean
  retired: string | null
  origin: string | null
  source: string | null
  visits: (string | null)[]
  // 出力のデータセット（DS-12 6.1）と、出力が自動で付ける共通の列（DS-12 6.2。2026-12-17）
  datasets: string[]
  common: SpecExportColumn[]
  groups: {
    oid: string
    label: string | null
    repeating: boolean
    summary: string | null
    summary_default: boolean
    items: SpecItem[]
  }[]
}

// 出力の列（フォームのタブの「症例情報」（SUBJECTS）と各フォームの「共通の列」。2026-12-17）。length が null なら値から決める。
// length_text はデータセットで長さが違う列（共通の列の NOTDONE など）の長さの文。data_type は出力の型（文字・数値）、
// codelist は OID と名前（フォームの項目と同じ形）。rand は割付の列（症例情報だけ）
export type SpecExportColumn = {
  name: string
  label: string
  data_type: string
  length: number | null
  length_text?: string | null
  codelist: { oid: string; name: string } | null
  source: string
  rand: boolean
}

export type SpecCodelist = {
  oid: string
  name: string | null
  data_type: string
  ct: string
  used_by: string[]
  // 割付の群のコードリスト（CL.ARM。randomization.arms から自動。画面では直せない）
  auto: boolean
  items: {
    code: string
    decode: string | null
    retired: string | null
  }[]
}

export type SpecCheck = {
  oid: string
  name: string | null
  category: string
  target: Expression
  condition: Expression | null
  assert: Expression | null
  message: string | null
  run_on: string
  active: boolean
  deviation: boolean
  // 対象と式（前提条件・満たすべき条件）が参照するフォーム（ビューアーのしぼり込み）
  forms: string[]
  tests: number
  origin: string | null
  source: string | null
}

export type SpecChangeDetail =
  | { attr: string; expression: false; before: string; after: string }
  | {
      attr: string
      expression: true
      before: Expression | null
      after: Expression | null
    }

export type SpecChange = {
  key: string
  kind: string
  op: "add" | "change" | "remove"
  op_label: string
  name: string
  migration: string
  breaking: boolean
  notes: string[]
  details: SpecChangeDetail[]
}

export type SpecView = {
  study: SpecStudy
  events: SpecEvent[]
  forms: SpecForm[]
  subjects: SpecExportColumn[]
  codelists: SpecCodelist[]
  checks: SpecCheck[]
  changes: SpecChange[]
}

// 「概要」に要るものだけ（施設に限った付与の人の概要の画面は、フォームの項目・SDV の印などを受け取らない。DS-03 11 章）
export type SpecOverviewView = {
  study: SpecStudy
  events: SpecEvent[]
  forms: Pick<SpecForm, "oid" | "name" | "retired">[]
}

// 版の詳細の「AI の変更とレビュー」（DS-03 8.3。StudyBuild::ReviewList）。2026-12-12 のユーザーの選択で、クエリの AI 下書きの画面と
// 同じ形（一覧で行を選ぶと右にパネル、要素ごとにレビュー済みにするか差し戻す）
export type ElementChangeOp = "create" | "add" | "change" | "remove"
export type ElementRow = { key: string; group: string; name: string; kind: string; op: ElementChangeOp; op_label: string; changed: string }
export type ReviewState = "unreviewed" | "approved" | "rejected"
export type ReviewRow = ElementRow & {
  state: ReviewState
  state_label: string
  decided: string | null
  comment: string | null
  // 差し戻した改訂と、差し戻しで「前」の内容に戻した改訂（差し戻しのとき）
  rejected_in: string | null
  reverted: string | null
  // 前の改訂での差し戻し（history）は、差し戻した改訂へのリンク
  link: string | null
  history: boolean
  authors: string
  own: boolean
  library_match: boolean
  // 「前」と今の表の形（追加は今の内容、削除は削除する前の内容、変更は前と今）
  shape: "add" | "change" | "remove"
  rows: SpecChangeDetail[]
  all: SpecChangeDetail[]
}
export type ElementList = {
  rows: ReviewRow[]
  counts: { unreviewed: number; approved: number; rejected: number }
  human: ElementRow[]
}
// レビューの操作（下書きの改訂だけ。操作は最新の改訂で、spec.review を持つ人）
export type SpecReview = {
  can_review: boolean
  latest: boolean
  latest_label: string | null
  latest_url: string | null
  urls: { approve: string; reject: string }
}

// 画面編集（DS-03 決定 3・10、11.1）: 欄の今の値（多言語のテキストは ja・en。なければ null）と、ためた直し（要素のキー → 属性 → 値）
export type TextPair = { ja: string; en: string }
type ItemEditValue = {
  label: TextPair | null
  help: TextPair | null
  range: { min?: number; max?: number } | null
  required: boolean
  numeric: boolean
  date: boolean
  cutoff_date: boolean
  cutoff_items: string[] | null
}
export type EditValues = {
  items: Record<string, ItemEditValue>
  forms: Record<string, { name: TextPair | null; instructions: TextPair | null; groups: { oid: string; label: TextPair | null }[] }>
  // forms: その Visit のフォームの並び（名称は表示の言語。retired はこの Visit かフォームで使用終了。2026-12-18）
  events: Record<string, { name: TextPair | null; forms: { oid: string; name: string; retired: boolean }[] }>
  codelists: Record<string, { data_type: string; items: { code: string; decode: TextPair | null }[] }>
  checks: Record<string, { active: boolean; message: TextPair | null }>
}
export type ElementEdit = Record<string, unknown>
export type SpecEdits = Record<string, ElementEdit>
export type SpecEditProps = {
  revision: number
  storage_key: string
  values: EditValues
  applied_from: number | null
  urls: { plan: string; apply: string }
}
export type EditPreview = {
  ok: true
  applicable: boolean
  no_change: boolean
  from: string
  to: string
  changes: SpecChange[]
  unreviewed: number
  digest: string
  errors: { path: string; message: string }[]
  // 今回の直しで増えた警告と、前の改訂からある警告（情報は出さない）
  warnings: { new: { path: string; message: string }[]; existing: { path: string; message: string }[]; base: boolean }
}
