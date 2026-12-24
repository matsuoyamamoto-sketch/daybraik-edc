// 症例とフォーム入力（DS-05）の画面の props。サーバ: SubjectsController・FormEntriesController・DataCapture::Presenter
import type { FormReview, SubjectReview } from "@/types/review"
import type { FormQueries } from "@/types/queries"

type SiteOption = { id: number; site_code: string; name: string; status: string }
type StudyInfo = { id: number; oid: string; name?: string }

// ------------------------------------------------------------ 症例一覧（症例 × Visit）
// rand_wait: 入力するフォームのない割付の Visit の、割付の前（DS-05 9 章）
type VisitStatus = "complete" | "partial" | "empty" | "query" | "rand_wait"
export type VisitCell = { status: VisitStatus; repeats: number; counts: Record<string, number> }
// Visit の予定（DS-05 7.2。サーバ: Subjects::Schedule）。日付は YYYY-MM-DD（起点の日がなければ null）
type ScheduleStatus = "done" | "undetermined" | "planned" | "soon" | "open" | "awaiting" | "overdue"
export type ScheduleSlot = {
  event_oid: string
  repeat_no: number
  opened: boolean
  status: ScheduleStatus
  anchor: string
  anchor_label: string
  target_on: string | null
  start_on: string | null
  end_on: string | null
  due_on: string | null
}
type GridSubject = {
  id: number
  subject_no: string
  status: string
  site_code: string
  registered_site_code: string | null
  enrolled_on: string
  withdrawn: boolean
  is_test: boolean
  open_queries: number
  visits: Record<string, VisitCell>
  // 症例単位の署名の状態（DS-10。症例単位の署名の試験だけ）
  signature: "signed" | "invalidated" | "unsigned" | null
  // Visit ごとの予定の印（いちばん急ぐ回。印のない Visit はキーがない）
  schedule: Record<string, ScheduleSlot>
}
export type Grid = { total: number; page: number; per_page: number; signatures: boolean; subjects: GridSubject[] }
type EventColumn = { oid: string; name: string | null; type: string }

export type SubjectsIndexProps = {
  study: StudyInfo
  version: string | null
  filters: { site?: number; status?: string; q?: string }
  statuses: { value: string; label: string }[]
  sites: SiteOption[]
  register_sites: SiteOption[]
  events: EventColumn[]
  grid: Grid | null
}

// ------------------------------------------------------------ 症例の詳細
export type SubjectInfo = {
  id: number
  subject_no: string
  status: string
  is_test: boolean
  lock_version: number
  site: SiteOption
  registered_site: SiteOption | null
  enrolled_on: string | null
  eligibility_confirmed_on: string | null
  randomized_on: string | null
  treatment_ended_on: string | null
  ended_on: string | null
  consent_withdrawn_on: string | null
  withdrawal_data_use: string | null
  ended: boolean
  transitions: string[]
  status_changed_at: string | null
}
// 症例の日付の項目（DS-05 4.2）: 同意取得日は CRF の値（complete: 入力完了のフォームの値か）。
// treatment_form・observation_form: 治療終了・完了と中止がそのフォーム（「名前（OID）」）の入力完了で変わる試験だけ
export type SubjectDates = {
  consent: { ref: string; form: string; value: string | null; complete: boolean } | null
  treatment_form: string | null
  observation_form: string | null
}
// row_counts: 行ごとに入力完了にするフォームの、削除していない行の数（DS-05 決定 12。ほかは null）
type EventFormLink = {
  oid: string
  name: string
  status: string
  retired: boolean
  href: string
  row_counts?: { complete: number; in_progress: number } | null
}
// can_close: フォームのない最後の回で、log の Visit でない（閉じて戻せる。DS-05 7.1）
type EventInstanceInfo = {
  id: number
  repeat_no: number
  opened_at: string
  after_end_confirmed: boolean
  forms: EventFormLink[]
  can_close: boolean
}
export type SubjectEvent = {
  oid: string
  name: string | null
  type: string
  repeating: boolean
  max_repeats: number | null
  retired: boolean
  after_end: boolean
  can_open: boolean
  // Visit の予定（開いた回と、まだ開いていない次の 1 回。ウィンドウのない Visit・終了した症例は空）
  schedule: ScheduleSlot[]
  instances: EventInstanceInfo[]
}
// 施設の移動（DS-05 4.1）: 今の施設（確認の窓に出し、移動の間に変わっていないかを DB が確かめる）と移動先の候補
export type TransferInfo = {
  from: SiteOption
  targets: SiteOption[]
}
// 割付（DS-09 12 章）。群は非盲検試験の arm だけ（盲検試験では常に null）
type RandomizationCheck = { key: string; ok: boolean; label: string; href: string | null }
export type RandomizationFactor = { item: string; label: string; value: string | null; level: string | null; ok?: boolean }
export type RandomizationInfo = {
  // 段（1 段目と、同じ症例の再割付の 2 段目から。DS-09 決定 23）
  stage: number
  trigger_event: string
  // 方式の名前（群が決まらない症例・割付のない群の症例は null）
  method: string | null
  // 群ごとの割付（DS-09 決定 22）: 症例の割付の名前（「割付 RB（群 B（…））」）と群。割付が 1 つの試験は null
  design: string | null
  cohort: string | null
  // 割付のない群の症例（決まった群。spec になければ null）
  unrandomized: { fixed_arm: string | null } | null
  // 2 段目からの次の段で、対象でない・2 つ以上に当たる（理由と前の段の群は出さない）。ほかは null
  target: { kind: "not_target" | "ambiguous" } | null
  allocation: {
    allocation_no: string
    seq: number
    allocated_on: string
    allocated_at: string
    allocated_by: string
    stratum: string
    factors: RandomizationFactor[]
  } | null
  arm: { code: string; name: string } | null
  readiness: { ready: boolean; checks: RandomizationCheck[]; factors: RandomizationFactor[] } | null
  unblindings: { at: string; reason: string; by: string }[]
  can: { allocate: boolean; unblind: boolean }
  // 2 段目からの割付のある試験か（緊急キーオープンがすべての段を開示すると添える）
  multi_stage: boolean
  urls: { allocate: string; unblind: string }
}
// 緊急キーオープンで開示した群（症例のすべての段。段の順）
export type UnblindArm = { stage: number; code: string; name: string; allocation_no: string }
export type UnblindResponse =
  | { ok: true; arms: UnblindArm[]; allocation_no: string; subject_no: string }
  | { ok: false; code: string; message: string; locked: boolean; first_reauth: boolean }

export type SubjectShowProps = {
  study: StudyInfo
  subject: SubjectInfo
  dates: SubjectDates
  events: SubjectEvent[]
  can: { entry: boolean; transfer: boolean }
  reauth: { first: boolean }
  transfer: TransferInfo
  registration: string | null
  // 割付の欄（段の順。割付のない試験は []）
  randomizations: RandomizationInfo[]
  // 責任医師の署名のカード・フォームの署名の一覧・フリーズとロックのメニュー（DS-10）
  review: SubjectReview
}

// ------------------------------------------------------------ フォーム入力
export type Choice = { code: string; label: string | null; retired: boolean }
export type ItemDef = {
  oid: string
  label: string | null
  data_type: string
  required: boolean
  control: string
  unit: string | null
  help: string | null
  length: number | null
  significant_digits: number | null
  // partial_date で許す不明の範囲（spec の allow_unknown。省略時は day）。ほかのデータ型は null
  allow_unknown?: "day" | "month_day" | null
  range: { min?: number | string; max?: number | string } | null
  show_if: string | null
  derivation: string | null
  retired: boolean
  choices: Choice[] | null
}
// summary_items: 入力画面でたたんだ行の要約に出す項目（spec。null なら初めの 3 項目。DS-05 13 章）
export type GroupDef = {
  oid: string
  label: string | null
  repeating: boolean
  layout: string
  summary_items?: string[] | null
  items: ItemDef[]
}
export type FormDef = { oid: string; name: string | null; instructions: string | null; version: string; groups: GroupDef[] }
export type StoredCell = { value: string | null; state: "value" | "not_done"; source: string; version: number }
// entry_status・completed_*: 行ごとに入力完了にするフォーム（log の Visit のフォーム。DS-05 決定 12）の行だけ（ほかは null）
export type StoredRow = {
  id: string
  row_no: number
  removed: boolean
  remove_reason: string | null
  entry_status?: "in_progress" | "complete" | null
  completed_at?: string | null
  completed_by?: string | null
  // 保存済みの値を変える・行を削除するのに理由が要るか（一度でも入力完了にした行・フォーム。DS-05 決定 13）
  reason_required?: boolean
  values: Record<string, StoredCell>
}
export type LogicResult = { hidden: string[]; derived: Record<string, string | null>; errors: Record<string, string> }
type FormInstanceInfo = {
  id: number
  entry_status: string
  lock_version: number
  completed_at: string | null
  completed_by: string | null
  version_id: number
} | null

export type FormEntryProps = {
  study: StudyInfo
  subject: { id: number; subject_no: string; status: string; site_code: string; href: string }
  event: { id: number; oid: string; repeat_no: number; name: string }
  form: FormDef
  form_instance: FormInstanceInfo
  // 行ごとに一時保存・入力完了にするフォーム（DS-05 決定 12）
  row_level?: boolean
  // 同じ Visit の次のフォーム（Visit の最後のフォームでは null。2026-12-13）
  next_form?: { oid: string; name: string; href: string } | null
  rows: Record<string, StoredRow[]>
  logic: LogicResult
  can_edit: boolean
  checks: { warnings: CheckWarning[] }
  queries: FormQueries
  // フリーズ・ロック、SDV の印、フォーム単位の署名（DS-10）
  review: FormReview
  urls: { save: string; evaluate: string; reopen: string; history: string }
}

// エディットチェックの fail の判定（DS-06 9 章）。key は「グループ.行.項目」、query は未解決のシステムクエリの状態
export type CheckWarning = { key: string; check: string; message: string; query: "open" | "answered" | null }

export type HistoryEvent = {
  at: string
  login: string
  action: string
  old_value: { value: string | null; state: string } | null
  new_value: { value: string | null; state: string; source?: string } | null
  reason: string | null
  origin: string
  channel: string
}
