// 割付（DS-09）の画面の値。非盲検の画面（Unblinded*）の値は割付責任者（rand.unblinded_view）にだけ渡る
import type { ExportJob } from "@/types/exports"

type MismatchRow = {
  site: string
  subject_no: string
  allocation_no: string
  item: string
  item_label: string
  rand_value: string | null
  rand_level: string | null
  current_value: string | null
  current_level: string | null
  level_changed: boolean
  current_version: number | null
  // 群ごとの割付・再割付（DS-09 決定 22・23）: 割付の id と、群の項目・対象の条件の項目の行か（水準の列は割付の id）
  rand_id: string
  cohort: boolean
  subject_href: string
  form_href: string | null
}
export type MismatchesProps = {
  study: { id: number; oid: string }
  // 割付の方式（割付が 2 つ以上の試験は null）
  method: string | null
  // 群ごとの割付の試験・2 段目からの割付のある試験・割付が 2 つ以上（割付の列を出す）
  cohorts: boolean
  stages: boolean
  multi: boolean
  rows: MismatchRow[]
  urls: { csv: string }
}

// ---- 非盲検の画面（rand.unblinded_view）
// rands: 割付を選ぶ欄（群ごとの割付で割付が 2 つ以上のときだけ。DS-09 決定 22）
export type UnblindedTabs = {
  active: string
  items: { key: string; label: string; url: string }[]
  rands?: { active: string; items: { id: string; label: string | null; url: string }[] } | null
}
type UnblindedBase = { unblinded: true; study: { id: number; oid: string }; method: string; tabs: UnblindedTabs }

type ArmInfo = { code: string; name: string; ratio?: number }
type AllocationRow = {
  seq: number
  allocation_no: string
  subject_no: string
  site: string
  allocated_on: string
  stratum: string
  arm: string
  design: string
}
export type AllocationsProps = UnblindedBase & {
  rows: AllocationRow[]
  arms: ArmInfo[]
  totals: Record<string, number>
  by_stratum: { stratum: string; total: number; counts: Record<string, number> }[]
  designs: number
}

export type ListInfo = {
  id: number
  rows: number
  sha256: string
  reason: string
  uploaded_at: string
  uploaded_by: string
  retired_at: string | null
  retire_reason: string | null
  retired_by: string | null
  used: number
  retire_url: string
}
export type ListsProps = UnblindedBase & {
  lists: ListInfo[]
  remaining: { stratum: string; total: number; remaining: number }[]
  list_method: boolean
  can_upload: boolean
  urls: { preview: string; create: string }
}
export type ListPreview = {
  file_name: string
  sha256: string
  format: string
  rows: number
  strata: { stratum: string; rows: number; counts: Record<string, number>; rand_no: boolean }[]
  arms: ArmInfo[]
}
export type ListPreviewResponse =
  | { ok: true; preview: ListPreview }
  | { ok: false; message: string; errors?: { path: string; message: string }[] }

export type VerificationRow = {
  id: number
  kind: "nightly" | "manual"
  run_at: string
  run_by: string
  through_seq: number
  allocations: number
  result: "match" | "mismatch" | "error"
  first_mismatch_seq: number | null
  report?: boolean | string | null
}
export type VerificationsProps = UnblindedBase & { verifications: VerificationRow[]; urls: { run: string } }
export type VerificationProps = UnblindedBase & { verification: VerificationRow & { report: string | null } }
// シミュレーション（DS-09 11 章。段階 22）: 版ごとの因子と水準（施設ごとの施設の因子は site: true で水準なし）、依頼の一覧
export type SimFactor = { item: string; label: string; site: boolean; levels: { code: string; label: string }[] | null }
export type SimVersion = { id: number; label: string; kind: string; method: string; list: boolean; factors: SimFactor[] }
export type SimulationRow = {
  id: number
  requested_at: string
  finished_at: string | null
  requested_by: string
  version: string
  subjects: number
  sites: number
  reps: number
  seed: number
  status: "queued" | "done" | "failed"
  rule_check: "match" | "mismatch" | "error" | null
  report: boolean
  report_url?: string
  error: string | null
}
type SimLimit = { min: number; max: number }
export type SimulationsProps = UnblindedBase & {
  versions: SimVersion[]
  current_version_id: number | null
  simulations: SimulationRow[]
  poll: boolean
  defaults: { subjects: number; sites: number; reps: number; seed: number }
  limits: { subjects: SimLimit; sites: SimLimit; reps: SimLimit; seed: SimLimit; work: number }
  urls: { create: string }
}
// 出力（割付群。DS-12 7.5。15-8）: 形式（csv・sas）と文字コードだけ。一覧は自分の割付群の出力
export type RandExportsProps = UnblindedBase & {
  formats: Option[]
  encodings: Option[]
  jobs: ExportJob[]
  poll: boolean
  urls: { create: string }
}
type Option = { value: string; label: string }

// キーオープン（DS-09 決定 21・8.1）。サイドバーの「キーオープン」の画面（Randomization::KeyOpenView#props）
export type KeyOpenStatus = "pending" | "approved" | "rejected" | "withdrawn"
export type KeyOpenEntry = {
  id: number
  status: KeyOpenStatus
  reason: string
  requested_by: string | null
  requested_at: string | null
  own: boolean
  decided_by: string | null
  decided_at: string | null
  comment: string | null
  signatures: { meaning: string; signer: string; at: string | null }[]
}
export type KeyOpenProps = {
  state: "not_locked" | "ready" | "pending" | "done"
  allocations: number
  current: KeyOpenEntry | null
  history: KeyOpenEntry[]
  lock_released: boolean
  can_request: boolean
  can_decide: boolean
  can_reject: boolean
  can_withdraw: boolean
  sign: { signer_name: string; first_reauth: boolean; meanings: { request: string; approve: string } }
  urls: { request: string; approve: string | null; reject: string | null; withdraw: string | null; locks: string | null }
}
