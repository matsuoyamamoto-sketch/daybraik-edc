// サーバ（InertiaController の inertia_share）がすべての画面に渡す値
import type { StudyClosed, StudyStatus } from "./lifecycle"

export type FlashData = {
  notice?: string
  alert?: string
}

export type NavLink = {
  key: string
  label: string
  href: string
}

// サイドバーの区切り（試験の画面は 5 つの見出しと「全体」。段階 24-2）
type NavSection = {
  key: string
  label: string
  links: NavLink[]
}

// サイドバーの一番上の試験の欄（試験の画面だけ。段階 24-2）
export type NavStudy = { oid: string; name: string; status: StudyStatus; status_label: string; url: string }

export type SessionTimeout = {
  idle_seconds: number
  warning_seconds: number
  extend_path: string
  login_path: string
}

type CurrentUser = {
  name: string
  login: string
  // 「Claude Code を開く」と「接続中のアプリ」を出すか（AI の下書きを作れる人。試験の画面ではその試験で判定。DS-08 決定 12）
  ai_tools: boolean
  // ヘッダーの利用者のメニュー（アカウント・MCP の接続。MCP の接続は MCP を使える人だけ。段階 24-2）
  menu: { account: string; connections: string | null }
}

// この環境の MCP（Claude Code での名前・URL・登録のコマンド・起動用プログラムの準備のコマンド。MCP を使える人だけ。2026-12-13・23）
export type McpServer = { name: string; url: string; add_command: string; setup_command: string }

export type Messages = { [key: string]: string | Messages }

// テスト用の役（UAT・開発。DS-01 5.7）。active: 切り替えている役、switch: この試験の切り替えの選択肢（uat.test を持つ人だけ）
export type TestRoleOption = { id: number; code: string; name: string }
export type TestRole = {
  active: {
    site: string
    site_name: string
    role: string
    role_name: string
    study_id: number
    site_id: number
    role_id: number
  } | null
  end_url: string
  switch: { url: string; sites: TestRoleOption[]; roles: TestRoleOption[] } | null
}

// 動いているソフトの版とソースの入手先（SoftwareInfo。ソースの URL は公開の後だけ）
export type SoftwareInfoData = { version: string | null; source_url: string | null; license: string | null }

export type SharedProps = {
  app: { name: string; locale: string; environment: string; software: SoftwareInfoData }
  current_user: CurrentUser | null
  mcp_server?: McpServer | null
  nav: NavSection[]
  nav_active: string | null
  nav_study?: NavStudy | null
  session_timeout: SessionTimeout
  password_expires_at: string | null
  test_role?: TestRole | null
  // 終了した試験の帯（DS-13 4.3。試験の画面で、試験が終了・アーカイブ済み・廃棄済みのとき）
  study_closed?: StudyClosed | null
  messages: Messages
  logout_path: string
  // 非盲検の画面（DS-09。割付の一覧・割付表・リプレイ検証）だけが true を渡す。帯の色を変えて「非盲検」を出す
  unblinded?: boolean
}
