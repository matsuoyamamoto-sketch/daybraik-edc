// Visit の予定（DS-05 7.2）の文。日付があれば「予定日（許容範囲）」と「入力期限」の 2 行（2026-12-15 のユーザーの指示「2 行で
// それぞれ箇条書きで出す」。components/ScheduleText.tsx が箇条書きにする）。起点の日がなければ、何を入れると予定が出るかの 1 行
import type { Translate } from "@/lib/i18n"
import type { ScheduleSlot } from "@/types/data_capture"

export function scheduleLines(slot: ScheduleSlot, t: Translate): string[] {
  if (!slot.start_on) {
    return [t(slot.anchor.startsWith("SYS.") ? "schedule.hint_system" : "schedule.hint_item", { anchor: slot.anchor_label })]
  }
  return [t("schedule.target", { target: slot.target_on, start: slot.start_on, end: slot.end_on }), t("schedule.due", { due: slot.due_on })]
}
