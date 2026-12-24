// 出力の画面（DS-12 7 章）の props（ExportsController#index）
export type Option = { value: string; label: string }

// required: いつも付ける形式（データ・ダミーデータは CSV。SAS の読込プログラムは CSV を読む。DS-12 4.6）。
// record: 記録の出力（15-6）。fields: 条件の欄（sites・cutoff・include_in_progress・period・ダミーデータの数）。
// sites: 選べる施設（施設を限った付与ならその施設だけ）。identifiable: identifiable の値を含められるか（種類と export.identifiable）
export type ExportKind = Option & {
  help: string
  formats: Option[]
  required: string | null
  record: boolean
  fields: string[]
  sites: Option[]
  identifiable: boolean
}

// label: 出力の記録の PDF（DS-12 4.8）の説明。ほかは null
type ExportFile = { name: string; rows: number; bytes: number; url: string }

export type ExportJob = {
  id: number
  number: string
  kind: string
  kind_label: string
  formats: string[]
  conditions: string
  identifiable: boolean
  status: "queued" | "recording" | "done" | "expired" | "failed"
  status_label: string
  requested_at: string
  snapshot_at: string | null
  elapsed: number | null
  expires_at: string | null
  files: ExportFile[]
  password_url: string | null // zip のパスワードの表示（DS-12 7.7）。ダミーデータと、完了でない依頼は null
  warnings: number
  error: string | null
}

export type ExportsProps = {
  study: { id: number; oid: string }
  kinds: ExportKind[]
  encodings: Option[]
  langs: Option[]
  defaults: { label_lang: string; encoding: string }
  dummy: Record<"subjects" | "site_count" | "missing_rate", { default: number; min: number; max: number }> & { seed_max: number }
  // キーオープン済み（DS-09 8.1）。データの出力の症例の CSV に本当の割付の列が入る
  key_open: boolean
  jobs: ExportJob[]
  poll: boolean
  urls: { create: string }
}

// 監査証跡・アクセスログのタブの「出力」の窓（15-6。今の絞り込みのまま依頼する。DS-12 決定 18）
export type AuditExport = {
  kind: "audit_trail" | "access_log"
  url: string
  formats: Option[]
  encodings: Option[]
  langs: Option[]
  defaults: { label_lang: string; encoding: string }
  can_identifiable: boolean
}

// 全体の監査証跡の画面の「出力」のタブ（15-6）
export type GlobalExportsListProps = { jobs: ExportJob[]; poll: boolean }
