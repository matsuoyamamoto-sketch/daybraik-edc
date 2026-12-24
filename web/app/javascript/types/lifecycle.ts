// 「終了とアーカイブ」の画面（DS-13 6 章。段階 16。StudyLifecycle::View#props）
export type StudyStatus = "setup" | "active" | "closed" | "archived" | "disposed"
export type LifecycleKind = "close" | "reopen" | "finalize" | "dispose" | "extend"
export type LifecycleStatus = "pending" | "approved" | "rejected" | "withdrawn"
export type ArchiveStatus =
  | "requested"
  | "built"
  | "verified"
  | "finalized"
  | "purging"
  | "purged"
  | "disposing"
  | "disposed"
  | "failed"
  | "void"

export type LifecycleEntry = {
  id: number
  number: string
  kind: LifecycleKind
  status: LifecycleStatus
  reason: string
  requested_by: string | null
  requested_at: string | null
  own: boolean
  decided_by: string | null
  decided_at: string | null
  comment: string | null
  signature: { signer: string; at: string | null } | null
}

export type Precondition = { name: string; ok: boolean; count: number | null }

// 最後のアーカイブ（16-2 の作成の進み具合・結果。作成の後の値は built_at があるときだけ）
export type ArchiveInfo = {
  number: string
  status: ArchiveStatus
  requested_at: string | null
  snapshot_at: string | null
  built_at: string | null
  unblinded_at: string | null
  verified_at: string | null
  error: string | null
  location: string | null
  manifest_sha256: string | null
  files: number | null
  rows: number | null
  verification: { tool: string; files: number; tables: number } | null
  // 16-4: 確定の承認で署名する表の要約値の SHA-256・満了日・確定の日時と、確定の後の DB からの削除の前提と進み具合
  tables_sha256: string | null
  retain_until: string | null
  finalized_at: string | null
  purge_readiness: PurgeReadiness[] | null
  purge: PurgeProgress | null
  retry_url: string | null
}

// DB からの削除の前提（Archives::PurgeReadiness。DS-13 9.1）
export type PurgeReadinessName = "object_lock" | "audit_verify" | "sig_verify" | "audit_export"
export type PurgeReadiness = { name: PurgeReadinessName; ok: boolean; at: string | null; value: string | number | null }

// DB からの削除の進み具合（管理タスク。DS-13 9.2〜9.5）
export type PurgeProgress = {
  started_at: string | null
  finished_at: string | null
  detached: number
  tables: number
  deleted: number | null
  verified_at: string | null
}

// 申請できる種類（試験の状態と条件による。16-4 で確定を足した）
export type RequestKind = "close" | "reopen" | "finalize"

export type LifecycleProps = {
  status: StudyStatus
  oid: string
  closed_at: string | null
  retention_years: number
  retain_until: string | null
  retain_until_preview: string
  preconditions: Precondition[]
  current: LifecycleEntry | null
  history: LifecycleEntry[]
  archive: ArchiveInfo | null
  can_request: RequestKind[]
  can_decide: boolean
  can_reject: boolean
  can_withdraw: boolean
  preconditions_changed: boolean
  sign: { signer_name: string; first_reauth: boolean }
  urls: {
    request: string
    approve: string | null
    reject: string | null
    withdraw: string | null
    locks: string | null
    queries: string | null
  }
}

// 終了した試験の帯（shared の study_closed。InertiaPages#study_closed_props）
export type StudyClosed = { status: "closed" | "archived" | "disposed"; at: string | null; url: string | null }
