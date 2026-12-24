// 全体のアーカイブの画面（DS-13 6.4・10・11 章。段階 16 の 16-5。Archives::GlobalView）
import type { ArchiveStatus, LifecycleKind, LifecycleStatus, StudyStatus } from "@/types/lifecycle"

export type ArchiveKind = "dispose" | "extend"
export type ArchiveNotices = { d180: string | null; d30: string | null }

export type ArchiveListRow = {
  number: string
  status: ArchiveStatus
  current: boolean
  study: { oid: string; name: string; status: StudyStatus }
  retain_until: string | null
  object_lock_until: string | null
  notices: ArchiveNotices
  pending: LifecycleKind | null
  url: string
}

export type ArchiveFile = { name: string; part: "archive" | "addendum" | "unblinded"; bytes: number; sha256: string; url: string | null }

export type ArchiveEntry = {
  id: number
  number: string
  kind: LifecycleKind
  status: LifecycleStatus
  reason: string
  retain_from: string | null
  retain_to: string | null
  requested_by: string | null
  requested_at: string | null
  own: boolean
  decided_by: string | null
  decided_at: string | null
  comment: string | null
  signature: { signer: string; at: string | null } | null
}

export type ArchiveDetail = {
  study: { oid: string; name: string; status: StudyStatus; closed_at: string | null; retention_years: number }
  archive: {
    number: string
    status: ArchiveStatus
    current: boolean
    location: string
    manifest_sha256: string | null
    requested_at: string | null
    built_at: string | null
    verified_at: string | null
    finalized_at: string | null
    purged_at: string | null
    disposed_at: string | null
    retain_until: string | null
    object_lock_until: string | null
    object_lock_at: string | null
    notices: ArchiveNotices
    disposal: { objects: number; audit_objects: number; note: string | null } | null
  }
  files: ArchiveFile[]
  can_manage: boolean
  downloadable: boolean
  current: ArchiveEntry | null
  history: ArchiveEntry[]
  can_request: ArchiveKind[]
  extend_limits: { min: string; max: string } | null
  can_decide: boolean
  can_reject: boolean
  can_withdraw: boolean
  polling: boolean
  sign: { signer_name: string; first_reauth: boolean }
  urls: { list: string; request: string; approve: string | null; reject: string | null; withdraw: string | null }
}
