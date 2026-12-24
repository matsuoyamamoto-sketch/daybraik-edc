// 電子署名・SDV・フリーズとロック（DS-10）の画面の型。サーバの Signatures::TargetView・Signatures::Worklist・Sdv::FormView・
// Sdv::Worklist・Locks::View の形

type SignatureEntry = {
  id: number
  signer_name: string
  signed_at: string
  reauth_kind: "id_password" | "password"
  valid: boolean
  invalidated_at: string | null
  invalidated_reason: string | null
  batch: number
}

// 署名できない理由（signatures.blockers.*）
type SignatureBlocker = "no_forms" | "incomplete" | "signed" | "locked" | "site_inactive"

export type SignatureCard = {
  target_type: "subject" | "form_instance"
  target_id: number
  target_ref: string
  status: "signed" | "invalidated" | "unsigned"
  current: SignatureEntry | null
  history: SignatureEntry[]
  meaning: string
  signer_name: string
  open_queries: number
  frozen: boolean
  blockers: SignatureBlocker[]
  permitted: boolean
  can_sign: boolean
  incomplete: { label: string; href: string }[]
  missing: { label: string }[]
  forms_total: number
}

type SignatureFormList = { forms: { label: string; href: string; status: string }[]; form_oids: string[] }

export type SignResponse =
  | { ok: true; count: number; message: string }
  | { ok: false; code: string; message: string; locked: boolean; first_reauth: boolean }

export type LockLevel = "freeze" | "lock"
type LockScope = "study" | "subject" | "form"

type LockRequest = { id: number; by: string | null; reason: string; at: string | null; own: boolean }

export type LockInfo = {
  id: number
  scope: LockScope
  level: LockLevel
  reason: string
  by: string | null
  at: string | null
  own: boolean
  target: string
  href: string | null
  site_code: string | null
  request: LockRequest | null
  can_release: boolean
  can_request: boolean
  can_decide?: boolean
}

export type LockMenuProps = {
  scope: LockScope
  target_id: number | null
  level: LockLevel | null
  locks: LockInfo[]
  form_locks: { freeze: number; lock: number } | null
  can_apply: LockLevel[]
  // 試験の単位で、キーオープンが承認済み（ロックの解除の申請の窓に「キーオープンの後」と出す。DS-09 8.1）
  key_open_done: boolean
  urls: { apply: string; release: string; request: string; list: string }
}

export type SdvMark = {
  item_data_id: number
  version: number
  required: boolean
  status: "done" | "pending" | "modified"
  record_id?: number
  by?: string | null
  at?: string | null
  prev_version?: number
  previous?: string | null
}

export type SdvProps = {
  marks: Record<string, SdvMark>
  required: number
  done: number
  modified: number
  can_record: boolean
  urls: { record: string; revoke: string }
  form_instance_id: number
  return_to: string | null // SDV の一覧から開いたときの戻り先（記録に成功したら戻る）
}

export type FormReview = {
  lock_level: LockLevel | null
  locks: LockMenuProps
  signature: SignatureCard | null
  sdv: SdvProps | null
  reauth: { first: boolean }
  urls: { sign: string }
}

export type SubjectReview = {
  signature: SignatureCard | null
  signature_forms: SignatureFormList | null
  locks: LockMenuProps
  urls: { sign: string }
}

export type Paged<T> = { total: number; page: number; per_page: number; rows: T[] }

export type SignatureRow = {
  target_id: number
  subject_id: number
  subject_no: string
  subject_status: string
  is_test: boolean
  site_code: string
  forms: number
  incomplete: number
  open_queries: number
  lock_level: LockLevel | null
  state: "ready" | "resign" | "in_progress" | "locked" | "signed"
  ready: boolean
  signed_at: string | null
  form_label: string | null
  href: string
}

export type SdvRow = {
  form_instance_id: number
  subject_id: number
  subject_no: string
  is_test: boolean
  site_code: string
  form_label: string
  entry_status: string
  sdv_status: "pending" | "partial" | "done" | "modified" | "not_required"
  required: number
  done: number
  lock_level: LockLevel | null
  last_verified_at: string | null
  modified: { label: string; previous: string | null; current: string }[]
  href: string
}

export type DecidedRequest = {
  id: number
  decision: "approve" | "reject"
  scope: LockScope
  subject_no: string | null
  site_code: string | null
  requested_by: string | null
  request_reason: string
  decided_by: string | null
  comment: string
  decided_at: string | null
}
