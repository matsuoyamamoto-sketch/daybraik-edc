// クエリ（DS-07）の画面の値（QueriesController・FormEntriesController の props と、やりとりのパネルの JSON）
export type QueryAction = "answer" | "requery" | "resolve" | "data_correct" | "cancel"
type QueryStatus = "open" | "answered" | "closed" | "cancelled"

type QueryRow = {
  id: number
  label: string
  number: string
  subject_no: string
  site_code: string
  event: string
  form: string
  item: string
  event_oid: string
  form_oid: string
  group: string
  row: number
  item_oid: string
  origin: string
  origin_label: string
  status: QueryStatus
  status_label: string
  text: string | null
  check: string | null
  age_days: number
  raised_at: string
  answered_at: string | null
  closed_at: string | null
  form_url: string
}

type QueryMessage = { kind: string; label: string; body: string | null; author: string | null; system: boolean; at: string }

export type QueryThread = QueryRow & {
  mcp_id: string
  answer_count: number
  reopen_count: number
  deviation: boolean
  outcome: string | null
  value: { state: string; text: string } | null
  messages: QueryMessage[]
  actions: QueryAction[]
  urls: { respond: string }
}

export type QueryCounts = { open: number; answered: number; closed: number }

// フォーム入力の画面のクエリ（その施設の query.read がなければ null）
export type FormQueries = {
  markers: Record<string, QueryCounts>
  form_instance_id: number | null
  can_raise: boolean
  open_query: number | null
  // 一覧から来たクエリの項目（"グループ.行番号.項目"。このフォームのクエリでなければ null。DS-05 13 章）
  open_query_cell: string | null
  urls: { threads: string; raise: string; check_text: string }
} | null

// やりとりのパネルの対象: 一覧の行（クエリ 1 件）か、フォームの項目（その項目のクエリすべて）
export type QueryPanelTarget =
  | { kind: "query"; id: number }
  | { kind: "item"; formInstanceId: number; group: string; row: number; item: string; label: string; canRaise: boolean }

type QueryOption = { value: string; label: string }

// クエリの画面の上のタブ（一覧・AI の下書き・集計。見られるものだけ）
export type QueryTabsProps = { active: string; items: { key: string; label: string; url: string; count?: number }[] }

export type QueriesIndexProps = {
  study: { id: number; oid: string }
  tabs: QueryTabsProps
  filters: { status: string; site?: string; origin?: string; form?: string; subject?: string; min_age?: string }
  options: { statuses: QueryOption[]; sites: QueryOption[]; origins: QueryOption[]; forms: QueryOption[] }
  list: { total: number; page: number; per_page: number; rows: QueryRow[] }
  open_query: number | null
  urls: { index: string; csv: string; threads: string }
}

// AI の下書き（DS-07 7.2）。番号は D-<id>
export type DraftStatus = "pending" | "approved" | "edited_approved" | "rejected" | "expired"

export type DraftRow = {
  id: number
  label: string
  number: string
  subject_no: string
  site_code: string
  event: string
  form: string
  item: string
  row: number
  item_oid: string
  priority: "high" | "normal" | "low"
  priority_label: string
  status: DraftStatus
  status_label: string
  text: string | null
  check: string | null
  age_days: number
  created_by: string | null
  created_at: string
  reject_reason: string | null
  expire_reason: string | null
  query_label: string | null
  form_url: string
  // 対象のフォーム（行ごとのフォームは行）の今の入力の状態
  entry_status: "in_progress" | "complete"
  entry_status_label: string
}

type DraftEvidence = { point: string; seen: string; now: string | null; changed: boolean }

export type DraftDetail = DraftRow & {
  mcp_id: string
  mcp_plan_id: string
  reason: string
  text_ja: string | null
  text_en: string | null
  value: { state: string; text: string } | null
  evidence: DraftEvidence[]
  decided_by: string | null
  decided_at: string | null
  actions: ("approve" | "reject")[]
  urls: { approve: string; reject: string }
}

export type QueryDraftsIndexProps = {
  study: { id: number; oid: string }
  tabs: QueryTabsProps
  filters: { status: string }
  options: { statuses: QueryOption[] }
  list: { total: number; page: number; per_page: number; rows: DraftRow[] }
  open_draft: number | null
  urls: { index: string; check_text: string }
}

// 集計（DS-07 10 章、7.3）
type SiteStat = {
  site_code: string
  total: number
  open: number
  answered: number
  median_answer_days: number | null
  avg_reopen: number | null
}

type DraftCounts = Record<DraftStatus, number> & { adoption_rate: number | null; oldest_pending_days: number | null }

export type QueryStatsProps = {
  study: { id: number; oid: string }
  tabs: QueryTabsProps
  filters: { group_by: string; status: string }
  options: { groups: QueryOption[]; statuses: QueryOption[] }
  groups: { keys: { key: string; label: string }[]; rows: { labels: Record<string, string>; count: number }[] }
  sites: SiteStat[]
  drafts: { counts: DraftCounts; reject_reasons: { id: number; label: string; reason: string; decided_at: string }[] } | null
  urls: { stats: string }
}
