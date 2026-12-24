// 症例の日付の流れ（段階 24-3。2026-12-21 のユーザーの選択「左から右への流れにする」）: 同意 → 登録 → 適格性 → 割付 → 治療終了 → 観察終了。
// 入った日は塗りの点、入力中の値は縁だけの点、まだの日は薄い縁の点。次の日が入っていれば間の線も濃くする。
// パソコンの幅では左から右へ、狭い幅では上から下へ並べる（styles/app.css の .edc-date-flow）
import { Text } from "@mantine/core"
import type { CSSProperties } from "react"

export type DateStep = {
  key: string
  label: string
  value: string
  state: "done" | "partial" | "none"
  note?: string
  testId?: string
}

export default function DateFlow({ steps, label }: { steps: DateStep[]; label: string }) {
  return (
    <ol className="edc-date-flow" style={{ "--edc-steps": steps.length } as CSSProperties} aria-label={label} data-testid="subject-date-flow">
      {steps.map((s, i) => (
        <li key={s.key} className="edc-date-step" data-state={s.state} data-next={steps[i + 1]?.state} data-testid={s.testId}>
          <span className="edc-date-dot" aria-hidden />
          <Text size="xs" c="dimmed">
            {s.label}
          </Text>
          <Text className="edc-num" fw={s.state === "done" ? 600 : undefined} c={s.state === "none" ? "dimmed" : undefined}>
            {s.value}
          </Text>
          {s.note && (
            <Text size="xs" c="dimmed">
              {s.note}
            </Text>
          )}
        </li>
      ))}
    </ol>
  )
}
