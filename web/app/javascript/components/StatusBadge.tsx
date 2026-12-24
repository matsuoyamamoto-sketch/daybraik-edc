// 状態のバッジ（UI の決まり: Badge は variant="light"）
import { Badge, type BadgeProps, type MantineColor } from "@mantine/core"
import { IconCalendarEvent } from "@tabler/icons-react"
import { useT } from "@/lib/i18n"

const SUBJECT_COLORS: Record<string, MantineColor> = {
  screening: "gray",
  enrolled: "cyan",
  randomized: "indigo",
  treatment_ended: "violet",
  completed: "teal",
  discontinued: "orange",
  screen_failed: "red",
}

const FORM_COLORS: Record<string, MantineColor> = {
  missing: "gray",
  not_started: "gray",
  in_progress: "yellow",
  complete: "teal",
  query_open: "red",
  sdv_done: "cyan",
  signed: "indigo",
  frozen: "blue",
  locked: "dark",
}

export const VISIT_COLORS: Record<string, MantineColor> = {
  complete: "teal",
  partial: "yellow",
  empty: "gray",
  query: "red",
  rand_wait: "violet",
}

// 目を向けなくてよい状態（Visit の「未入力」と予定の「予定日未定」）は、塗りなしの灰色の枠と字にする（段階 24-3。2026-12-21 の
// ユーザーの選択「未入力と予定日未定を枠だけに」）。大きさは light と同じ（どちらも 1px の枠を持つ）
const QUIET: Pick<BadgeProps, "variant" | "color" | "styles"> = {
  variant: "outline",
  color: "gray",
  styles: { root: { borderColor: "var(--mantine-color-gray-3)", color: "var(--mantine-color-gray-7)" } },
}

// 症例一覧の Visit の状態のバッジの色（凡例も同じ）
export function visitBadgeProps(status: string): Pick<BadgeProps, "variant" | "color" | "styles"> {
  return status === "empty" ? QUIET : { variant: "light", color: VISIT_COLORS[status] }
}

// fullWidth: セルの幅いっぱいに広げる（症例一覧の表で Visit のバッジと大きさをそろえる）
export function SubjectStatusBadge({ status, testId, fullWidth }: { status: string; testId?: string; fullWidth?: boolean }) {
  const t = useT()
  return (
    <Badge variant="light" color={SUBJECT_COLORS[status] ?? "gray"} fullWidth={fullWidth} data-testid={testId}>
      {t(`statuses.${status}`)}
    </Badge>
  )
}

export function FormStatusBadge({ status, size = "sm" }: { status: string; size?: "xs" | "sm" | "md" }) {
  const t = useT()
  return (
    <Badge variant="light" size={size} color={FORM_COLORS[status] ?? "gray"}>
      {t(`form_status.${status}`)}
    </Badge>
  )
}

// Visit の予定の印（DS-05 7.2）: もうすぐ（青）・実施できる（緑）・入力待ち（橙）・期限切れ（赤）・予定日未定（灰）。
// Visit の入力の状態のバッジと見分けるため、暦の印を付ける
const SCHEDULE_COLORS: Record<string, MantineColor> = {
  done: "teal",
  undetermined: "gray",
  planned: "gray",
  soon: "blue",
  open: "green",
  awaiting: "orange",
  overdue: "red",
}

// size: 症例一覧で印だけのセルは、状態のバッジと同じ高さ（md）にする（2026-12-15 のユーザーの指示）
export function ScheduleBadge({ status, testId, fullWidth, size = "xs" }: { status: string; testId?: string; fullWidth?: boolean; size?: "xs" | "md" }) {
  const t = useT()
  const look = status === "undetermined" ? QUIET : { variant: "light", color: SCHEDULE_COLORS[status] ?? "gray" }
  return (
    <Badge
      {...look}
      size={size}
      leftSection={<IconCalendarEvent size={size === "xs" ? 11 : 14} />}
      fullWidth={fullWidth}
      data-testid={testId}
    >
      {t(`schedule.status.${status}`)}
    </Badge>
  )
}
