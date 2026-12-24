// 日付不明を許す日付（partial_date）の入力欄（DS-05 5.1。2026-12-13 のユーザーの選択: 文字の欄＋カレンダー）。
// 文字の欄には今までどおり YYYY-MM-DD・YYYY-MM-UN（日が不明）・YYYY-UN-UN（月日が不明）を打てる。右のカレンダーで日を選ぶと
// YYYY-MM-DD が入り、カレンダーの下の「日は不明」で表示中の年月（YYYY-MM-UN）、「月日は不明」で表示中の年（YYYY-UN-UN）が入る。
// 「月日は不明」は spec の allow_unknown: month_day の項目だけ（省略時は日だけ不明を許す）。値の確かめはサーバ（DataCapture::Normalize）
import { ActionIcon, Button, Group, Popover, Stack, TextInput, type TextInputProps } from "@mantine/core"
import { DatePicker } from "@mantine/dates"
import { IconCalendar } from "@tabler/icons-react"
import { useState } from "react"
import { useT } from "@/lib/i18n"

type Props = Omit<TextInputProps, "value" | "onChange"> & {
  value: string
  onChange: (value: string) => void
  monthDay: boolean
  testId?: string
}

const pad = (n: number) => String(n).padStart(2, "0")

// 欄の文字から、カレンダーで選んだ日（日まで分かるときだけ）と最初に見せる月を読む
export function parsePartial(text: string): { day: string | null; month: string | null } {
  const m = text
    .normalize("NFKC")
    .trim()
    .toUpperCase()
    .replace(/\//g, "-")
    .match(/^(\d{4})(?:-(\d{1,2}|UN))?(?:-(\d{1,2}|UN))?$/)
  if (!m) return { day: null, month: null }
  const year = Number(m[1])
  const mon = m[2] && m[2] !== "UN" ? Number(m[2]) : null
  const day = m[3] && m[3] !== "UN" ? Number(m[3]) : null
  if (mon !== null && (mon < 1 || mon > 12)) return { day: null, month: null }
  const month = `${m[1]}-${pad(mon ?? 1)}-01`
  if (mon === null || day === null) return { day: null, month }
  const d = new Date(Date.UTC(year, mon - 1, day))
  const valid = d.getUTCMonth() === mon - 1 && d.getUTCDate() === day
  return { day: valid ? `${m[1]}-${pad(mon)}-${pad(day)}` : null, month }
}

function today(): string {
  const d = new Date()
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-01`
}

export default function PartialDateInput({ value, onChange, monthDay, testId, disabled, readOnly, ...rest }: Props) {
  const t = useT()
  const [opened, setOpened] = useState(false)
  const parsed = parsePartial(value)
  // カレンダーに表示中の月（月・年の画面で選んだ先も含む）。開くたびに欄の値の月から始める
  const [shownMonth, setShownMonth] = useState(parsed.month ?? today())
  const open = () => {
    setShownMonth(parsed.month ?? today())
    setOpened(true)
  }
  const set = (v: string) => {
    onChange(v)
    setOpened(false)
  }
  const ym = shownMonth.slice(0, 7)
  const year = shownMonth.slice(0, 4)
  const editable = !disabled && !readOnly
  return (
    <Popover opened={opened} onChange={setOpened} position="bottom-start" shadow="md" trapFocus withinPortal>
      <Popover.Target>
        <TextInput
          {...rest}
          disabled={disabled}
          readOnly={readOnly}
          value={value}
          onChange={(e) => onChange(e.currentTarget.value)}
          data-testid={testId}
          rightSection={
            editable ? (
              <ActionIcon
                variant="subtle"
                color="gray"
                size="sm"
                onClick={() => (opened ? setOpened(false) : open())}
                aria-label={t("form.partial.open")}
                data-testid={testId && `${testId}-calendar`}
              >
                <IconCalendar size={16} />
              </ActionIcon>
            ) : undefined
          }
        />
      </Popover.Target>
      <Popover.Dropdown data-testid={testId && `${testId}-picker`}>
        <Stack gap="xs">
          <DatePicker
            value={parsed.day}
            onChange={(d) => d && set(d)}
            date={shownMonth}
            onDateChange={setShownMonth}
            size="sm"
          />
          <Group gap="xs" justify="flex-end">
            <Button size="compact-xs" variant="light" onClick={() => set(`${ym}-UN`)} data-testid={testId && `${testId}-day-unknown`}>
              {t("form.partial.day_unknown", { value: `${ym}-UN` })}
            </Button>
            {monthDay && (
              <Button
                size="compact-xs"
                variant="light"
                onClick={() => set(`${year}-UN-UN`)}
                data-testid={testId && `${testId}-month-unknown`}
              >
                {t("form.partial.month_unknown", { value: `${year}-UN-UN` })}
              </Button>
            )}
          </Group>
        </Stack>
      </Popover.Dropdown>
    </Popover>
  )
}
