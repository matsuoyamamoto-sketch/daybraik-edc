// フォームの 1 項目（DS-05 6 章、13 章）。データ型と control で入力の部品を決める。
// 数値の単位は NumberInput の rightSection、誤り・警告は項目の直下の Alert（赤: 入力の誤り、橙: 表示条件・式の警告、
// 黄: エディットチェックに合わない保存済みの値。DS-06 9 章）
import {
  ActionIcon,
  Alert,
  Badge,
  Button,
  Checkbox,
  Group,
  NumberInput,
  Radio,
  Select,
  Stack,
  Text,
  Textarea,
  TextInput,
  Tooltip,
} from "@mantine/core"
import { DateInput, TimeInput } from "@mantine/dates"
import { IconAlertTriangle, IconCalculator, IconHistory, IconMessage, IconMessagePlus } from "@tabler/icons-react"
import type { ReactNode } from "react"
import PartialDateInput from "@/components/form/PartialDateInput"
import { useT } from "@/lib/i18n"
import { reasonKind, sortCodes, toList, type CellDraft } from "@/lib/formModel"
import type { CheckWarning, Choice, ItemDef, StoredCell } from "@/types/data_capture"
import type { QueryCounts } from "@/types/queries"

export type ItemFieldProps = {
  item: ItemDef
  value: string | string[] | null
  notDone: boolean
  draft: CellDraft | undefined
  stored: StoredCell | undefined
  reasonRequired: boolean
  derivedValue?: string | null
  hiddenWithValue: boolean
  error?: string
  reasonError?: string
  logicError?: string
  checkWarnings?: CheckWarning[]
  readOnly: boolean
  testId: string
  // 目立たせる（クエリの一覧から来た項目。DS-05 13 章）
  highlight?: boolean
  onChange: (next: { value?: string | string[] | null; notDone?: boolean; reason?: string }) => void
  onHistory?: () => void
  // クエリの印（DS-07 11 章）。未解決があれば件数（未回答は橙、回答済みだけなら青）、閉じたものだけなら灰。
  // クエリがなく発行できるときは「クエリを出す」。押すとやりとりのパネル（決定 13）
  queries?: QueryCounts
  canRaiseQuery?: boolean
  onQueries?: () => void
  // SDV の印とチェック（DS-10 5 章。sdv.record を持つ人だけ）と、SDV の後に修正された値の注記
  sdv?: ReactNode
  sdvNote?: ReactNode
}

// 日付の入力: YYYY-MM-DD のほか YYYY/MM/DD・YYYYMMDD を受け付ける（正規化と検証はサーバ）
function parseDateText(raw: string): string | null {
  const s = raw.trim().replace(/\//g, "-")
  const m = /^(\d{4})-?(\d{1,2})-?(\d{1,2})$/.exec(s)
  if (!m) return null
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])]
  const date = new Date(Date.UTC(y, mo - 1, d))
  if (date.getUTCFullYear() !== y || date.getUTCMonth() !== mo - 1 || date.getUTCDate() !== d) return null
  return `${m[1]}-${String(mo).padStart(2, "0")}-${String(d).padStart(2, "0")}`
}

// 1 つだけ選ぶ項目の部品（値が空のとき）: control: checkbox はチェック 1 つ、radio か auto で選択肢が 5 つまでならラジオ、ほかは選択欄。
// CRF 見本（StudyVersions/CrfSample）が、選択欄の項目に選択肢の一覧を添えるかを決めるのにも使う
export function singleChoiceControl(item: ItemDef, choices: Choice[]): "checkbox" | "radio" | "select" {
  if (item.control === "checkbox" && (item.choices ?? []).length > 0) return "checkbox"
  if (item.control === "radio" || (item.control === "auto" && choices.length <= 5)) return "radio"
  return "select"
}

function single(value: string | string[] | null): string {
  return Array.isArray(value) ? value.join(",") : (value ?? "")
}

export function ItemField(props: ItemFieldProps) {
  const { item, value, notDone, draft, stored, readOnly, onChange } = props
  const t = useT()
  const derived = item.derivation !== null
  // 自動計算の項目と閲覧だけ（入力の権限がない・ロック中など）の項目は「使えない欄」（disabled。字が薄い）にせず、読むだけの欄にして
  // 薄い灰色の地にふつうの濃さの字で出す（値が入っているかがわかりにくい、とユーザー。2026-12-13。見た目は styles/app.css の
  // data-derived・data-readonly。ラジオ・チェックは選んだものがふつうの色で見える）
  const viewOnly = readOnly && !derived
  const disabled = !derived && !readOnly && (notDone || (item.retired && !stored))
  const locked = readOnly || derived // 値を変えられない
  const label = (
    // 文字と印をそのまま並べる（箱で囲むと、後に付く必須の「*」が次の行に落ちる）
    <>
      {item.label ?? item.oid}
      {derived && (
        <Badge variant="light" color="cyan" size="xs" ml={6} style={{ verticalAlign: "middle" }} leftSection={<IconCalculator size={12} />}>
          {t("form.derived")}
        </Badge>
      )}
      {item.retired && (
        <Badge variant="light" color="gray" size="xs" ml={6} style={{ verticalAlign: "middle" }}>
          {t("form.retired_item")}
        </Badge>
      )}
    </>
  )
  const common = {
    label,
    description: item.help ?? undefined,
    withAsterisk: item.required && !derived,
    disabled,
    readOnly: locked,
    "data-testid": props.testId,
    ...(derived ? { "data-derived": "true" } : {}),
    ...(viewOnly ? { "data-readonly": "true" } : {}),
  }
  const shown = derived ? (props.derivedValue ?? stored?.value ?? "") : notDone ? "" : single(value)
  // 保存済みの使用終了の選択肢は、選ばれているときだけ出す
  const choices = (item.choices ?? []).filter((c) => !c.retired || toList(stored?.value).includes(c.code))
  const choiceLabel = (c: { code: string; label: string | null; retired: boolean }) =>
    `${c.label ?? c.code}${c.retired ? t("form.retired_choice") : ""}`

  let input: ReactNode
  switch (item.data_type) {
    case "integer":
    case "float":
      input = (
        <NumberInput
          {...common}
          value={shown}
          onValueChange={(v) => onChange({ value: v.value })}
          onChange={() => undefined}
          allowDecimal={item.data_type === "float"}
          hideControls
          inputMode={item.data_type === "float" ? "decimal" : "numeric"}
          rightSection={
            item.unit ? (
              <Text size="sm" c="dimmed" pr={8}>
                {item.unit}
              </Text>
            ) : undefined
          }
          rightSectionWidth={item.unit ? "auto" : undefined}
          rightSectionPointerEvents="none"
          className="edc-num"
          w={item.unit ? 240 : 200}
        />
      )
      break
    case "date":
      input = (
        <DateInput
          {...common}
          value={shown === "" ? null : shown}
          onChange={(v) => onChange({ value: v ?? "" })}
          valueFormat="YYYY-MM-DD"
          dateParser={(raw) => parseDateText(raw)}
          placeholder={t("form.placeholders.date")}
          clearable={!disabled && !locked}
          w={200}
        />
      )
      break
    case "time":
      input = <TimeInput {...common} value={shown} onChange={(e) => onChange({ value: e.currentTarget.value })} w={160} />
      break
    case "partial_date": {
      // 文字の欄＋カレンダー。月日の不明は spec の allow_unknown: month_day の項目だけ（2026-12-13 のユーザーの選択）
      const monthDay = item.allow_unknown === "month_day"
      input = (
        <PartialDateInput
          {...common}
          testId={props.testId}
          value={shown}
          onChange={(v) => onChange({ value: v })}
          monthDay={monthDay}
          placeholder={t(monthDay ? "form.placeholders.partial_date" : "form.placeholders.partial_date_day")}
          className="edc-num"
          w={280}
        />
      )
      break
    }
    case "datetime":
      input = (
        <TextInput
          {...common}
          value={shown}
          onChange={(e) => onChange({ value: e.currentTarget.value })}
          placeholder={t("form.placeholders.datetime")}
          className="edc-num"
          w={240}
        />
      )
      break
    case "single_choice":
      // control: checkbox は 1 番目の選択肢を「チェック = その値」とする（spec の解説書）。ほかの値が保存されていれば選択欄で出す
      if (singleChoiceControl(item, choices) === "checkbox" && (shown === "" || shown === item.choices![0].code)) {
        const on = item.choices![0]
        input = (
          <Checkbox.Group
            {...common}
            value={shown === "" ? [] : [shown]}
            onChange={(v) => onChange({ value: v.includes(on.code) ? on.code : "" })}
          >
            <Checkbox mt={6} value={on.code} label={choiceLabel(on)} disabled={disabled} data-testid={`${props.testId}-box`} />
          </Checkbox.Group>
        )
      } else if (singleChoiceControl(item, choices) === "radio") {
        input = (
          <Radio.Group {...common} value={shown} onChange={(v) => onChange({ value: v })}>
            <Group gap="md" mt={6}>
              {choices.map((c) => (
                <Radio key={c.code} value={c.code} label={choiceLabel(c)} disabled={disabled || (c.retired && shown !== c.code)} />
              ))}
              {!disabled && !locked && shown !== "" && (
                <Button variant="subtle" color="gray" size="compact-xs" onClick={() => onChange({ value: "" })}>
                  {t("common.reset")}
                </Button>
              )}
            </Group>
          </Radio.Group>
        )
      } else {
        input = (
          <Select
            {...common}
            value={shown === "" ? null : shown}
            onChange={(v) => onChange({ value: v ?? "" })}
            data={choices.map((c) => ({ value: c.code, label: choiceLabel(c), disabled: c.retired && shown !== c.code }))}
            placeholder={t("form.choose")}
            clearable={!disabled && !locked}
            searchable={choices.length > 10}
            w={320}
          />
        )
      }
      break
    case "multi_choice":
      input = (
        <Checkbox.Group {...common} value={notDone ? [] : toList(value)} onChange={(v) => onChange({ value: sortCodes(v, item) })}>
          <Group gap="md" mt={6}>
            {choices.map((c) => (
              <Checkbox
                key={c.code}
                value={c.code}
                label={choiceLabel(c)}
                disabled={disabled || (c.retired && !toList(value).includes(c.code))}
              />
            ))}
          </Group>
        </Checkbox.Group>
      )
      break
    default:
      input =
        item.control === "textarea" || (item.length ?? 0) > 200 ? (
          <Textarea
            {...common}
            value={shown}
            onChange={(e) => onChange({ value: e.currentTarget.value })}
            autosize
            minRows={2}
            maxLength={item.length ?? undefined}
          />
        ) : (
          <TextInput
            {...common}
            value={shown}
            onChange={(e) => onChange({ value: e.currentTarget.value })}
            maxLength={item.length ?? undefined}
          />
        )
  }

  return (
    <Stack
      gap={6}
      data-cell={props.testId}
      data-highlight={props.highlight ? "true" : undefined}
      style={props.highlight ? { outline: "2px solid var(--mantine-color-orange-5)", outlineOffset: 6, borderRadius: 4 } : undefined}
    >
      <Group align="flex-end" gap="sm" wrap="nowrap">
        <div style={{ flex: "1 1 auto", minWidth: 0 }}>{input}</div>
        {viewOnly && notDone && (
          <Badge variant="light" color="gray" mb={10} data-testid={`${props.testId}-not-done-badge`}>
            {t("form.not_done")}
          </Badge>
        )}
        {!derived && !readOnly && !(item.retired && !stored) && (
          <Checkbox
            label={t("form.not_done")}
            checked={notDone}
            onChange={(e) =>
              onChange({ notDone: e.currentTarget.checked, value: e.currentTarget.checked ? null : (stored?.value ?? null) })
            }
            mb={8}
            // 横の並びで縮めない（選択肢が多いと「未実施」が 1 字ずつ縦に折れた。aCRF・入力画面。2026-12-21）
            style={{ flexShrink: 0 }}
            data-testid={`${props.testId}-not-done`}
          />
        )}
        {props.sdv}
        {props.onQueries && (
          <QueryMarker counts={props.queries} canRaise={props.canRaiseQuery === true} onClick={props.onQueries} testId={props.testId} />
        )}
        {stored && props.onHistory && (
          <Tooltip label={t("form.history")} withArrow>
            <ActionIcon variant="subtle" color="gray" onClick={props.onHistory} mb={4} aria-label={t("form.history")}>
              <IconHistory size={18} />
            </ActionIcon>
          </Tooltip>
        )}
      </Group>
      {props.reasonRequired && draft && (
        <TextInput
          label={t(`form.reason_${reasonKind(draft, stored)}`)}
          placeholder={t("form.reason_placeholder")}
          value={draft.reason}
          onChange={(e) => onChange({ reason: e.currentTarget.value })}
          withAsterisk
          error={props.reasonError}
          maxLength={1000}
          size="xs"
          w={420}
          data-testid={`${props.testId}-reason`}
        />
      )}
      {props.sdvNote}
      {props.hiddenWithValue && (
        <Alert color="orange" variant="light" icon={<IconAlertTriangle size={16} />} py={6}>
          {t("form.hidden_has_value")}
        </Alert>
      )}
      {props.logicError && (
        <Alert color="orange" variant="light" icon={<IconAlertTriangle size={16} />} py={6}>
          {props.logicError}
        </Alert>
      )}
      {props.checkWarnings?.map((w) => (
        <Alert
          key={w.check}
          color="yellow"
          variant="light"
          icon={<IconAlertTriangle size={16} />}
          py={6}
          data-testid={`${props.testId}-check`}
        >
          <Group gap="xs" wrap="nowrap" align="flex-start">
            <Text size="sm" style={{ flex: 1 }}>
              {w.message}
            </Text>
            <Badge variant="outline" color="gray" size="sm">
              {w.check}
            </Badge>
            {w.query && (
              <Badge color="orange" size="sm">
                {t(`form.check_query_${w.query}`)}
              </Badge>
            )}
          </Group>
        </Alert>
      ))}
      {props.error && (
        <Alert color="red" variant="light" icon={<IconAlertTriangle size={16} />} py={6} data-testid={`${props.testId}-error`}>
          {props.error}
        </Alert>
      )}
    </Stack>
  )
}

function QueryMarker({
  counts,
  canRaise,
  onClick,
  testId,
}: {
  counts?: QueryCounts
  canRaise: boolean
  onClick: () => void
  testId: string
}) {
  const t = useT()
  const unresolved = (counts?.open ?? 0) + (counts?.answered ?? 0)
  const any = unresolved + (counts?.closed ?? 0) > 0
  if (!any && !canRaise) return null
  if (!any) {
    return (
      <Tooltip label={t("queries.panel.raise")} withArrow>
        <ActionIcon
          variant="subtle"
          color="gray"
          onClick={onClick}
          mb={4}
          aria-label={t("queries.panel.raise")}
          data-testid={`${testId}-queries`}
        >
          <IconMessagePlus size={18} />
        </ActionIcon>
      </Tooltip>
    )
  }
  const label = t("queries.panel.marker", { open: counts?.open ?? 0, answered: counts?.answered ?? 0, closed: counts?.closed ?? 0 })
  return (
    <Tooltip label={label} withArrow>
      <Button
        size="compact-sm"
        variant={unresolved > 0 ? "light" : "subtle"}
        color={(counts?.open ?? 0) > 0 ? "orange" : unresolved > 0 ? "blue" : "gray"}
        leftSection={<IconMessage size={16} />}
        onClick={onClick}
        mb={4}
        aria-label={label}
        data-testid={`${testId}-queries`}
      >
        {unresolved > 0 ? unresolved : ""}
      </Button>
    </Tooltip>
  )
}
