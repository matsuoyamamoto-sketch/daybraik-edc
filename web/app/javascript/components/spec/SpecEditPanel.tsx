// 画面編集の右のパネル（DS-03 決定 3・10、11.1。2026-12-12 のユーザーの選択）: 行の「編集」で開き、その要素の直せる属性だけを出す。
// 「編集中に入れる」で今の値と変わった属性だけをためる（その PC のブラウザ。適用は「変更を確かめる」の窓）。式・構造は出さない
import { ActionIcon, Alert, Badge, Button, Checkbox, Code, Group, NumberInput, Stack, Text, TextInput, Textarea } from "@mantine/core"
import { IconArrowDown, IconArrowUp } from "@tabler/icons-react"
import { useState, type ReactNode } from "react"
import { useT } from "@/lib/i18n"
import { compact, emptyPair, pairOf, rangeEdit, textEdit, type RangeInput } from "@/lib/specEdits"
import type { EditValues, ElementEdit, TextPair } from "@/types/spec_view"

export type EditTarget = { key: string; name: string }
type Props = {
  target: EditTarget
  values: EditValues
  pending: ElementEdit | undefined
  onPut: (attrs: ElementEdit | null) => void
  onClose: () => void
}

// ためた直しを今の値に重ねる（null は消した属性）
const overlay = (original: TextPair | null, pending: unknown): TextPair =>
  pending === undefined ? pairOf(original) : pending === null ? emptyPair() : pairOf(pending as TextPair)

function TextPairField({
  label,
  value,
  onChange,
  multiline = false,
  required = false,
  testId,
}: {
  label: string
  value: TextPair
  onChange: (next: TextPair) => void
  multiline?: boolean
  required?: boolean
  testId: string
}) {
  const t = useT()
  const Field = multiline ? Textarea : TextInput
  const extra = multiline ? { autosize: true, minRows: 2 } : {}
  return (
    <Stack gap={4}>
      <Text size="sm" fw={600}>
        {label}
      </Text>
      <Field
        {...extra}
        label={t("study_build.edit.ja")}
        required={required}
        maxLength={2000}
        value={value.ja}
        error={required && value.ja.trim() === "" ? t("study_build.edit.field_errors.text_required") : undefined}
        onChange={(e) => onChange({ ...value, ja: e.currentTarget.value })}
        data-testid={`${testId}-ja`}
      />
      <Field
        {...extra}
        label={t("study_build.edit.en")}
        maxLength={2000}
        value={value.en}
        onChange={(e) => onChange({ ...value, en: e.currentTarget.value })}
        data-testid={`${testId}-en`}
      />
    </Stack>
  )
}

// 種類ごとの欄: state（欄の値）・edit（今の値と変わった属性）・invalid（入れられない理由）・欄の描画
type FormModel = { edit: ElementEdit; invalid: boolean; body: ReactNode }

function useItemForm(key: string, values: EditValues, pending: ElementEdit): FormModel {
  const t = useT()
  const v = values.items[key.slice("item:".length)]
  const range = pending.range !== undefined ? (pending.range as RangeInput | null) : v.range
  const [label, setLabel] = useState(overlay(v.label, pending.label))
  const [help, setHelp] = useState(overlay(v.help, pending.help))
  const [min, setMin] = useState<number | string>(range?.min ?? "")
  const [max, setMax] = useState<number | string>(range?.max ?? "")
  const [required, setRequired] = useState((pending.required as boolean | undefined) ?? v.required)
  const [cutoff, setCutoff] = useState((pending.cutoff_date as boolean | undefined) ?? v.cutoff_date)
  const order = typeof min === "number" && typeof max === "number" && min > max
  const edit = compact({
    label: textEdit(v.label, label),
    help: textEdit(v.help, help, true),
    range: v.numeric ? rangeEdit(v.range, { min, max }) : undefined,
    required: required !== v.required ? required : undefined,
    cutoff_date: v.date && cutoff !== v.cutoff_date ? cutoff : undefined,
  })
  const body = (
    <>
      <TextPairField label={t("study_build.edit.label")} value={label} onChange={setLabel} required testId="edit-label" />
      <TextPairField label={t("study_build.edit.help")} value={help} onChange={setHelp} multiline testId="edit-help" />
      {v.numeric && (
        <Stack gap={4}>
          <Text size="sm" fw={600}>
            {t("study_build.edit.range")}
          </Text>
          <Group grow>
            <NumberInput label={t("study_build.edit.range_min")} value={min} onChange={setMin} data-testid="edit-range-min" />
            <NumberInput
              label={t("study_build.edit.range_max")}
              value={max}
              onChange={setMax}
              error={order ? t("study_build.edit.field_errors.range_order") : undefined}
              data-testid="edit-range-max"
            />
          </Group>
          <Text size="xs" c="dimmed">
            {t("study_build.edit.range_hint")}
          </Text>
        </Stack>
      )}
      <Checkbox
        label={t("study_build.edit.required")}
        checked={required}
        onChange={(e) => setRequired(e.currentTarget.checked)}
        data-testid="edit-required"
      />
      {v.date && (
        <Checkbox
          label={t("study_build.edit.cutoff_date")}
          description={
            v.cutoff_items && cutoff
              ? t("study_build.edit.cutoff_items", { items: v.cutoff_items.join(t("common.dot")) })
              : t("study_build.edit.cutoff_hint")
          }
          checked={cutoff}
          onChange={(e) => setCutoff(e.currentTarget.checked)}
          data-testid="edit-cutoff-date"
        />
      )}
    </>
  )
  return { edit, invalid: label.ja.trim() === "" || order, body }
}

function useFormForm(key: string, values: EditValues, pending: ElementEdit): FormModel {
  const t = useT()
  const v = values.forms[key.slice("form:".length)]
  const pendingGroups = (pending.groups ?? {}) as Record<string, { label: TextPair | null }>
  const [name, setName] = useState(overlay(v.name, pending.name))
  const [instructions, setInstructions] = useState(overlay(v.instructions, pending.instructions))
  const [groups, setGroups] = useState<Record<string, TextPair>>(() =>
    Object.fromEntries(v.groups.map((g) => [g.oid, overlay(g.label, pendingGroups[g.oid]?.label)])),
  )
  const groupEdits = Object.fromEntries(
    v.groups.flatMap((g) => {
      const e = textEdit(g.label, groups[g.oid], true)
      return e === undefined ? [] : [[g.oid, { label: e }]]
    }),
  )
  const edit = compact({
    name: textEdit(v.name, name),
    instructions: textEdit(v.instructions, instructions, true),
    groups: Object.keys(groupEdits).length > 0 ? groupEdits : undefined,
  })
  const body = (
    <>
      <TextPairField label={t("study_build.edit.name")} value={name} onChange={setName} required testId="edit-name" />
      <TextPairField
        label={t("study_build.edit.instructions")}
        value={instructions}
        onChange={setInstructions}
        multiline
        testId="edit-instructions"
      />
      {v.groups.map((g) => (
        <TextPairField
          key={g.oid}
          label={t("study_build.edit.group_label", { oid: g.oid })}
          value={groups[g.oid]}
          onChange={(next) => setGroups((prev) => ({ ...prev, [g.oid]: next }))}
          testId={`edit-group-${g.oid}`}
        />
      ))}
    </>
  )
  return { edit, invalid: name.ja.trim() === "", body }
}

// Visit は名称と、フォームの並び（↑↓ で並べ替えるだけ。足す・消す・使用終了は YAML か Claude Code。2026-12-18 のユーザーの選択）
function useEventForm(key: string, values: EditValues, pending: ElementEdit): FormModel {
  const t = useT()
  const v = values.events[key.slice("event:".length)]
  const original = v.forms.map((f) => f.oid)
  const byOid = Object.fromEntries(v.forms.map((f) => [f.oid, f]))
  const [name, setName] = useState(overlay(v.name, pending.name))
  // ためた並びは、今のフォームを全部 1 回ずつ並べたものだけ使う（そうでなければ今の並び）
  const [order, setOrder] = useState<string[]>(() => {
    const stored = Array.isArray(pending.forms) ? (pending.forms as unknown[]).map(String) : []
    const same = stored.length === original.length && JSON.stringify([...stored].sort()) === JSON.stringify([...original].sort())
    return same ? stored : original
  })
  const moved = order.some((oid, index) => oid !== original[index])
  const move = (index: number, delta: number) =>
    setOrder((prev) => {
      const next = [...prev]
      ;[next[index], next[index + delta]] = [next[index + delta], next[index]]
      return next
    })
  const body = (
    <>
      <TextPairField label={t("study_build.edit.name")} value={name} onChange={setName} required testId="edit-name" />
      {order.length > 1 && (
        <Stack gap="xs">
          <Text size="sm" fw={600}>
            {t("study_build.edit.forms_order")}
          </Text>
          <Text size="xs" c="dimmed">
            {t("study_build.edit.forms_order_hint")}
          </Text>
          <Stack gap={6} data-testid="edit-forms-order">
            {order.map((oid, index) => (
              <Group key={oid} gap="xs" wrap="nowrap" data-testid={`edit-form-${oid}`}>
                <Group gap={2} wrap="nowrap">
                  <ActionIcon
                    variant="default"
                    size="md"
                    aria-label={t("study_build.edit.move_up", { code: oid })}
                    disabled={index === 0}
                    onClick={() => move(index, -1)}
                    data-testid={`edit-form-up-${oid}`}
                  >
                    <IconArrowUp size={14} />
                  </ActionIcon>
                  <ActionIcon
                    variant="default"
                    size="md"
                    aria-label={t("study_build.edit.move_down", { code: oid })}
                    disabled={index === order.length - 1}
                    onClick={() => move(index, 1)}
                    data-testid={`edit-form-down-${oid}`}
                  >
                    <IconArrowDown size={14} />
                  </ActionIcon>
                </Group>
                <Code>{oid}</Code>
                <Text size="sm" c={byOid[oid].retired ? "dimmed" : undefined}>
                  {byOid[oid].name}
                </Text>
                {byOid[oid].retired && (
                  <Badge size="xs" color="gray" variant="light">
                    {t("study_build.edit.forms_order_retired")}
                  </Badge>
                )}
              </Group>
            ))}
          </Stack>
        </Stack>
      )}
    </>
  )
  return { edit: compact({ name: textEdit(v.name, name), forms: moved ? order : undefined }), invalid: name.ja.trim() === "", body }
}

// 選択肢は表示の文を直し、↑↓ で並べ替えるだけ（足す・消すは YAML か Claude Code。2026-12-13 のユーザーの選択）
function useCodelistForm(key: string, values: EditValues, pending: ElementEdit): FormModel {
  const t = useT()
  const v = values.codelists[key.slice("codelist:".length)]
  const original = v.items.map((i) => i.code)
  const pendingDecodes = (pending.decodes ?? {}) as Record<string, TextPair>
  const [decodes, setDecodes] = useState<Record<string, TextPair>>(() =>
    Object.fromEntries(v.items.map((i) => [i.code, overlay(i.decode, pendingDecodes[i.code])])),
  )
  // ためた並びは、今の選択肢を全部 1 回ずつ並べたものだけ使う（そうでなければ今の並び）
  const [order, setOrder] = useState<string[]>(() => {
    const stored = Array.isArray(pending.order) ? (pending.order as unknown[]).map(String) : []
    const same = stored.length === original.length && JSON.stringify([...stored].sort()) === JSON.stringify([...original].sort())
    return same ? stored : original
  })
  const decodeEdits = Object.fromEntries(
    v.items.flatMap((i) => {
      const e = textEdit(i.decode, decodes[i.code])
      return e === undefined ? [] : [[i.code, e]]
    }),
  )
  const moved = order.some((code, index) => code !== original[index])
  const edit = compact({ decodes: Object.keys(decodeEdits).length > 0 ? decodeEdits : undefined, order: moved ? order : undefined })
  const move = (index: number, delta: number) =>
    setOrder((prev) => {
      const next = [...prev]
      ;[next[index], next[index + delta]] = [next[index + delta], next[index]]
      return next
    })
  const setDecode = (code: string, next: Partial<TextPair>) => setDecodes((prev) => ({ ...prev, [code]: { ...prev[code], ...next } }))
  const body = (
    <>
      <Text size="sm" fw={600}>
        {t("study_build.edit.decodes")}
      </Text>
      <Text size="xs" c="dimmed">
        {t("study_build.edit.order_hint")}
      </Text>
      <Stack gap="xs" data-testid="edit-order">
        {order.map((code, index) => (
          <Group key={code} align="flex-start" wrap="nowrap" gap="xs" data-testid={`edit-choice-${code}`}>
            <Group gap={2} wrap="nowrap" mt={4}>
              <ActionIcon
                variant="default"
                size="md"
                aria-label={t("study_build.edit.move_up", { code })}
                disabled={index === 0}
                onClick={() => move(index, -1)}
                data-testid={`edit-up-${code}`}
              >
                <IconArrowUp size={14} />
              </ActionIcon>
              <ActionIcon
                variant="default"
                size="md"
                aria-label={t("study_build.edit.move_down", { code })}
                disabled={index === order.length - 1}
                onClick={() => move(index, 1)}
                data-testid={`edit-down-${code}`}
              >
                <IconArrowDown size={14} />
              </ActionIcon>
            </Group>
            <Code mt={8} miw={40}>
              {code}
            </Code>
            <TextInput
              flex={1}
              aria-label={`${code} ${t("study_build.edit.ja")}`}
              placeholder={t("study_build.edit.ja")}
              value={decodes[code].ja}
              error={decodes[code].ja.trim() === ""}
              onChange={(e) => setDecode(code, { ja: e.currentTarget.value })}
              data-testid={`edit-decode-${code}-ja`}
            />
            <TextInput
              flex={1}
              aria-label={`${code} ${t("study_build.edit.en")}`}
              placeholder={t("study_build.edit.en")}
              value={decodes[code].en}
              onChange={(e) => setDecode(code, { en: e.currentTarget.value })}
              data-testid={`edit-decode-${code}-en`}
            />
          </Group>
        ))}
      </Stack>
    </>
  )
  return { edit, invalid: v.items.some((i) => decodes[i.code].ja.trim() === ""), body }
}

function useCheckForm(key: string, values: EditValues, pending: ElementEdit): FormModel {
  const t = useT()
  const v = values.checks[key.slice("check:".length)]
  const [active, setActive] = useState((pending.active as boolean | undefined) ?? v.active)
  const [message, setMessage] = useState(overlay(v.message, pending.message))
  const edit = compact({ active: active !== v.active ? active : undefined, message: textEdit(v.message, message) })
  const body = (
    <>
      <Checkbox
        label={t("study_build.edit.active")}
        checked={active}
        onChange={(e) => setActive(e.currentTarget.checked)}
        data-testid="edit-active"
      />
      <TextPairField label={t("study_build.edit.message")} value={message} onChange={setMessage} multiline required testId="edit-message" />
    </>
  )
  return { edit, invalid: message.ja.trim() === "", body }
}

const FORMS = { item: useItemForm, form: useFormForm, event: useEventForm, codelist: useCodelistForm, check: useCheckForm } as const

// 種類ごとの欄（hooks の数を変えないため、パネルは要素ごとに key を付けて作り直す）
function EditForm({ target, values, pending, onPut, onClose }: Props) {
  const t = useT()
  const kind = target.key.split(":", 1)[0] as keyof typeof FORMS
  const model = FORMS[kind](target.key, values, pending ?? {})
  const empty = Object.keys(model.edit).length === 0
  return (
    <Stack gap="md" data-testid="edit-panel">
      <Text size="xs" c="dimmed">
        {t("study_build.edit.panel_hint")}
      </Text>
      <Code fz="xs">{target.key}</Code>
      {model.body}
      {empty && (
        <Alert color="gray" variant="light" p="xs">
          <Text size="sm">{t("study_build.edit.no_diff")}</Text>
        </Alert>
      )}
      <Group>
        <Button onClick={() => onPut(model.edit)} disabled={empty || model.invalid} data-testid="edit-put">
          {t("study_build.edit.put")}
        </Button>
        {pending && (
          <Button variant="light" color="red" onClick={() => onPut(null)} data-testid="edit-remove">
            {t("study_build.edit.remove")}
          </Button>
        )}
        <Button variant="default" onClick={onClose}>
          {t("study_build.edit.cancel")}
        </Button>
      </Group>
    </Stack>
  )
}

export function editable(key: string, values: EditValues): boolean {
  const [kind, name] = [key.split(":", 1)[0], key.slice(key.indexOf(":") + 1)]
  const table = {
    item: values.items,
    form: values.forms,
    event: values.events,
    codelist: values.codelists,
    check: values.checks,
  } as Record<string, Record<string, unknown> | undefined>
  return !!table[kind]?.[name]
}

export default function SpecEditPanel(props: Props) {
  if (!editable(props.target.key, props.values)) return null
  return <EditForm key={props.target.key} {...props} />
}
