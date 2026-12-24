// 監査証跡の画面（DS-12 8 章）の値
import type { AuditExport, GlobalExportsListProps } from "@/types/exports"

export type AuditTabs = { active: string; items: { key: string; label: string; url: string }[] }
type AuditOption = { value: string; label: string }

// export: 監査証跡・アクセスログのタブの「出力」の窓（15-6）。ほかのタブでは null
type AuditBase = { scope: "study" | "global"; study: { id: number; oid: string } | null; tabs: AuditTabs; export?: AuditExport | null }

// 項目の値の監査証跡は { value, state }。ほかの操作は任意の JSON
type AuditValue = unknown

export type AuditRow = {
  seq: number
  at: string
  at_utc: string
  actor: string
  actor_name: string | null
  channel: string
  channel_label: string
  origin: string
  origin_label: string
  action: string
  action_label: string | null
  action_description: string | null
  target_type: string | null
  target_ref: string | null
  subject_no: string | null
  event_oid: string | null
  event: string | null
  form_oid: string | null
  form: string | null
  item_oid: string | null
  item: string | null
  row_no: number | null
  old_value: AuditValue
  new_value: AuditValue
  masked: boolean
  reason: string | null
  request_id: string
  mcp_plan_id: string | null
  // テスト用の役で操作した記録の印（施設番号/ロールのコード。DS-01 5.7）
  test_role: string | null
}

export type AccessRow = {
  id: number
  at: string
  at_utc: string
  event: string
  event_label: string
  actor: string | null
  login_attempted: string | null
  channel: string
  channel_label: string
  tool: string | null
  tool_label: string | null
  // 返した症例の番号と、フォーム（VISIT/FORM）
  subjects: string[]
  forms: string[]
  filters: Record<string, unknown> | null
  returned: Record<string, unknown> | null
  request_id: string
  client_ip: string | null
  user_agent: string | null
}

type SearchPage<R> = { rows: R[]; next_cursor: number | null }

export type AuditTrailProps = AuditBase & {
  filters: Record<string, string>
  options: { forms: AuditOption[]; items: Record<string, AuditOption[]>; users: string[] }
  error: string | null
  page: SearchPage<AuditRow>
}

export type AccessLogProps = AuditBase & {
  filters: Record<string, string>
  options: { events: AuditOption[]; users: string[] }
  error: string | null
  page: SearchPage<AccessRow>
}

export type VerificationRow = {
  id: number
  kind: string
  kind_label: string
  at: string
  by: string
  checked: number
  mismatches: number
  ids: number[]
  result: "match" | "mismatch"
  result_label: string
}

export type ListInfo = { total: number; page: number; per_page: number }

export type VerificationsProps = AuditBase & {
  rows: VerificationRow[]
  list: ListInfo
  urls: { verify: string; index: string }
}

export type PlanRow = {
  id: number
  number: string
  tool: string
  effect: string
  effect_label: string
  env: string
  creator: string | null
  created_at: string
  applied_at: string
  state: "applied" | "pending" | "expired" | "not_applicable"
  state_label: string
  error_count: number | null
  warning_count: number | null
}

export type PlanMessage = { severity?: string; path?: string; message?: string; code?: string }

export type PlanDetail = PlanRow & {
  client: string | null
  digest: string
  request_id: string
  applied_request_id: string | null
  expires_at: string
  errors: PlanMessage[]
  warnings: PlanMessage[]
  changes: string
  truncated: number | null
}

export type PlansProps = AuditBase & {
  filters: Record<string, string>
  error: string | null
  options: { states: AuditOption[]; tools: string[]; users: string[] }
  rows: PlanRow[]
  list: ListInfo
  urls: { index: string; plan: string }
}

export type AuditExportsProps = AuditBase & GlobalExportsListProps
