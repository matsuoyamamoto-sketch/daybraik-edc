// Visit の予定の文（DS-05 7.2）: 日付があれば「予定日（許容範囲）」と「入力期限」を 2 行の箇条書きに（2026-12-15 のユーザーの指示）、
// 起点の日がなければ何を入れると予定が出るかを 1 行で出す。症例一覧の吹き出しと症例の詳細の予定の行で使う
import { List, Text } from "@mantine/core"
import { useT } from "@/lib/i18n"
import { scheduleLines } from "@/lib/schedule"
import type { ScheduleSlot } from "@/types/data_capture"

export default function ScheduleText({ slot, dimmed = false }: { slot: ScheduleSlot; dimmed?: boolean }) {
  const t = useT()
  const lines = scheduleLines(slot, t)
  const c = dimmed ? "dimmed" : undefined
  if (lines.length === 1) {
    return (
      <Text size="xs" c={c}>
        {lines[0]}
      </Text>
    )
  }
  return (
    <List size="xs" c={c} spacing={0} withPadding data-testid={`schedule-text-${slot.event_oid}-${slot.repeat_no}`}>
      {lines.map((line) => (
        <List.Item key={line}>{line}</List.Item>
      ))}
    </List>
  )
}
