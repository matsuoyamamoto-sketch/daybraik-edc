// サイドバーの項目のアイコン（段階 24-2。すべて 16px・同じ線の太さ）。キーはサーバの nav_link のキー（InertiaPages#nav_sections）。
// 試験の画面の入口のリンク（StudiesController#study_links のキー）も同じアイコン（段階 24-4。import・check_runs はそこだけ）
import {
  IconArchive,
  IconBook2,
  IconBox,
  IconBuildingHospital,
  IconChartBar,
  IconChecklist,
  IconClipboardCheck,
  IconDownload,
  IconFileImport,
  IconFileText,
  IconForms,
  IconGitCompare,
  IconHistory,
  IconHome,
  IconKey,
  IconLayoutDashboard,
  IconListCheck,
  IconListSearch,
  IconLock,
  IconLockOpen,
  IconMessageQuestion,
  IconRocket,
  IconSignature,
  IconUserCog,
  IconUsers,
  IconUsersGroup,
  type Icon,
} from "@tabler/icons-react"

const ICONS: Record<string, Icon> = {
  study: IconLayoutDashboard,
  subjects: IconUsers,
  queries: IconMessageQuestion,
  signatures: IconSignature,
  sdv: IconChecklist,
  locks: IconLock,
  key_open: IconLockOpen,
  lifecycle: IconArchive,
  rand_mismatches: IconGitCompare,
  rand_unblinded: IconKey, // 非盲検（前から鍵とオレンジ）
  versions: IconForms,
  release: IconRocket,
  sites: IconBuildingHospital,
  requests: IconClipboardCheck,
  protocols: IconFileText,
  members: IconUsersGroup,
  kri: IconChartBar,
  exports: IconDownload,
  audit: IconHistory,
  home: IconHome,
  admin_users: IconUserCog,
  global_audit: IconListSearch,
  institutions: IconBook2,
  archives: IconBox,
  import: IconFileImport,
  check_runs: IconListCheck,
}

export function NavIcon({ name }: { name: string }) {
  const Component = ICONS[name] ?? IconLayoutDashboard
  return <Component size={16} stroke={1.6} />
}
