// 出力の画面（DS-12 7 章。2026-12-13 のユーザーの決定で 1 つの画面）: 上で種類・形式・条件を選んで依頼し、下に自分の依頼の一覧と
// ダウンロード（ExportJobsTable。作成中は 5 秒ごとに読み直す）。
// ダミーデータ（決定 23）は施設・identifiable の代わりに症例数・施設数・欠測の割合・シード値を入れる（シード値は空なら作るときに決める）。
// 記録（15-6。2026-12-16 のユーザーの決定）: 種類ごとに画面で見られる権限で選べ、条件の欄は種類ごと（fields）。
// 監査証跡・アクセスログはここでは期間だけ（ほかの絞り込みは監査証跡の画面の「出力」から）。文字コードは CSV を選んだときだけ
import { useForm } from "@inertiajs/react"
import { Alert, Button, Card, Checkbox, Group, MultiSelect, NumberInput, SegmentedControl, Select, Stack, Text, Title } from "@mantine/core"
import { DateInput } from "@mantine/dates"
import { IconFileExport } from "@tabler/icons-react"
import type { FormEvent } from "react"
import ExportJobsTable from "@/components/ExportJobsTable"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"
import type { ExportsProps } from "@/types/exports"

export { POLL_MS, elapsedText, formatBytes } from "@/components/ExportJobsTable"

type DummyKey = "subjects" | "site_count" | "missing_rate" | "seed"
const DUMMY_KEYS: DummyKey[] = ["subjects", "site_count", "missing_rate", "seed"]

export default function ExportsIndex({ kinds, encodings, langs, defaults, dummy, key_open, jobs, poll, urls }: ExportsProps) {
  const t = useT()
  const first = kinds[0]
  const form = useForm({
    kind: first?.value ?? "",
    formats: first ? [first.formats[0].value] : [],
    options: {
      label_lang: defaults.label_lang,
      encoding: defaults.encoding,
      sites: [] as string[],
      cutoff: null as string | null,
      include_in_progress: false,
      from: null as string | null,
      to: null as string | null,
      subjects: dummy.subjects.default as number | string,
      site_count: dummy.site_count.default as number | string,
      missing_rate: dummy.missing_rate.default as number | string,
      seed: "" as number | string,
    },
    include_identifiable: false,
  })
  const kind = kinds.find((k) => k.value === form.data.kind)
  const has = (field: string) => kind?.fields.includes(field) ?? false
  const isDummy = form.data.kind === "dummy"
  const withCsv = form.data.formats.includes("csv") || form.data.formats.includes("sas")
  const setOptions = (patch: Partial<typeof form.data.options>) => form.setData("options", { ...form.data.options, ...patch })

  // 種類ごとに使う条件だけを送る（ほかの条件はサーバが断る）。文字コードは CSV を選んだときだけ
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.transform((d) => {
      const o = d.options
      const options: Record<string, unknown> = { label_lang: o.label_lang }
      if (d.formats.includes("csv") || d.formats.includes("sas")) options.encoding = o.encoding
      if (d.kind === "dummy") DUMMY_KEYS.forEach((k) => (options[k] = o[k] === "" ? null : o[k]))
      if (has("sites")) options.sites = o.sites
      if (has("cutoff")) options.cutoff = o.cutoff || null
      if (has("include_in_progress")) options.include_in_progress = o.include_in_progress
      if (has("period")) Object.assign(options, { from: o.from || null, to: o.to || null })
      return { ...d, options, include_identifiable: kind?.identifiable ? d.include_identifiable : false }
    })
    form.post(urls.create, { preserveScroll: true, onSuccess: () => form.setData("include_identifiable", false) })
  }

  return (
    <>
      <PageHeader title={t("exports.title")} description={t("exports.lead")} />
      {kind && (
        <Card withBorder mb="lg" component="form" onSubmit={submit} data-testid="export-form">
          <Title order={3} size="h4" mb="sm">
            {t("exports.new")}
          </Title>
          <Stack gap="sm">
            <Group gap="xl" align="flex-start">
              <Select
                label={t("exports.kind")}
                data={kinds.map((k) => ({ value: k.value, label: k.label }))}
                value={form.data.kind}
                allowDeselect={false}
                onChange={(v) => {
                  const k = kinds.find((x) => x.value === v)
                  form.setData((d) => ({ ...d, kind: v ?? d.kind, formats: k ? [k.formats[0].value] : [], options: { ...d.options, sites: [] } }))
                }}
                w={220}
                data-testid="export-kind"
              />
              <Stack gap={4}>
                <Text size="sm" fw={500}>
                  {t("exports.format")}
                </Text>
                <Checkbox.Group value={form.data.formats} onChange={(v) => form.setData("formats", v)}>
                  <Group gap="md" mt={6}>
                    {kind.formats.map((f) => (
                      <Checkbox
                        key={f.value}
                        value={f.value}
                        label={f.label}
                        disabled={kind.formats.length === 1 || f.value === kind.required}
                        data-testid={`export-format-${f.value}`}
                      />
                    ))}
                  </Group>
                </Checkbox.Group>
              </Stack>
              {withCsv && (
                <Stack gap={4}>
                  <Text size="sm" fw={500}>
                    {t("exports.encoding")}
                  </Text>
                  <SegmentedControl data={encodings} value={form.data.options.encoding} onChange={(v) => setOptions({ encoding: v })} data-testid="export-encoding" />
                </Stack>
              )}
              <Stack gap={4}>
                <Text size="sm" fw={500}>
                  {t("exports.label_lang")}
                </Text>
                <SegmentedControl data={langs} value={form.data.options.label_lang} onChange={(v) => setOptions({ label_lang: v })} data-testid="export-lang" />
              </Stack>
            </Group>
            <Text size="xs" c="dimmed" data-testid="export-kind-help">
              {kind.help} {kind.record && t("exports.record_help")} {form.data.formats.includes("sas") && t("exports.sas_help")}{" "}
              {withCsv && form.data.options.encoding === "cp932" && t("exports.encoding_help")}
            </Text>
            {isDummy && (
              <Group gap="md" align="flex-start" data-testid="export-dummy">
                {(["subjects", "site_count", "missing_rate"] as const).map((k) => (
                  <NumberInput
                    key={k}
                    label={t(`exports.dummy.${k}`)}
                    value={form.data.options[k]}
                    onChange={(v) => setOptions({ [k]: v })}
                    min={dummy[k].min}
                    max={dummy[k].max}
                    allowDecimal={false}
                    allowNegative={false}
                    clampBehavior="strict"
                    description={t("exports.dummy.range", { min: dummy[k].min, max: dummy[k].max })}
                    w={150}
                    data-testid={`export-dummy-${k}`}
                  />
                ))}
                <NumberInput
                  label={t("exports.dummy.seed")}
                  value={form.data.options.seed}
                  onChange={(v) => setOptions({ seed: v })}
                  min={0}
                  max={dummy.seed_max}
                  allowDecimal={false}
                  allowNegative={false}
                  clampBehavior="strict"
                  placeholder={t("exports.dummy.seed_placeholder")}
                  description={t("exports.dummy.seed_help")}
                  w={260}
                  data-testid="export-dummy-seed"
                />
              </Group>
            )}
            {(has("sites") || has("cutoff")) && (
              <Group gap="md" align="flex-start">
                {has("sites") && (
                  <MultiSelect
                    label={t("exports.sites")}
                    placeholder={form.data.options.sites.length === 0 ? t("exports.sites_placeholder") : undefined}
                    data={kind.sites}
                    value={form.data.options.sites}
                    onChange={(v) => setOptions({ sites: v })}
                    searchable
                    clearable
                    w={360}
                    data-testid="export-sites"
                  />
                )}
                {has("cutoff") && (
                  <DateInput
                    label={t("exports.cutoff")}
                    placeholder={t("exports.cutoff_placeholder")}
                    description={t("exports.cutoff_help")}
                    value={form.data.options.cutoff}
                    onChange={(v) => setOptions({ cutoff: v })}
                    valueFormat="YYYY-MM-DD"
                    clearable
                    maw={520}
                    style={{ flex: 1 }}
                    data-testid="export-cutoff"
                  />
                )}
              </Group>
            )}
            {/* 監査証跡・アクセスログ（15-6）: 期間（出力者のタイムゾーンの日付）。ほかの絞り込みは監査証跡の画面の「出力」から */}
            {has("period") && (
              <Group gap="md" align="flex-end" data-testid="export-period">
                <DateInput
                  label={t("exports.period_from")}
                  value={form.data.options.from}
                  onChange={(v) => setOptions({ from: v })}
                  valueFormat="YYYY-MM-DD"
                  clearable
                  w={170}
                  data-testid="export-from"
                />
                <DateInput
                  label={t("exports.period_to")}
                  value={form.data.options.to}
                  onChange={(v) => setOptions({ to: v })}
                  valueFormat="YYYY-MM-DD"
                  clearable
                  w={170}
                  data-testid="export-to"
                />
                <Text size="xs" c="dimmed" mb={8}>
                  {t("exports.period_help")}
                </Text>
              </Group>
            )}
            {/* キーオープン済み（DS-09 8.1）: データの出力の症例の CSV に本当の割付の列が入る */}
            {key_open && form.data.kind === "data" && (
              <Alert color="orange" variant="light" data-testid="export-key-open">
                {t("exports.key_open_note")}
              </Alert>
            )}
            {/* 入力中のデータ（決定 28）: 既定は入力完了だけ。含めると横持ちに FORMSTAT（入力の状態）が付く */}
            {has("include_in_progress") && (
              <Checkbox
                label={t("exports.in_progress")}
                description={t("exports.in_progress_help")}
                checked={form.data.options.include_in_progress}
                onChange={(e) => setOptions({ include_in_progress: e.currentTarget.checked })}
                data-testid="export-in-progress"
              />
            )}
            {kind.identifiable && (
              <Checkbox
                label={t("exports.identifiable")}
                description={t("exports.identifiable_help")}
                checked={form.data.include_identifiable}
                onChange={(e) => form.setData("include_identifiable", e.currentTarget.checked)}
                data-testid="export-identifiable"
              />
            )}
            <Group>
              <Button type="submit" leftSection={<IconFileExport size={16} />} loading={form.processing} disabled={form.data.formats.length === 0} data-testid="export-submit">
                {t("exports.submit")}
              </Button>
            </Group>
          </Stack>
        </Card>
      )}
      <ExportJobsTable jobs={jobs} poll={poll} />
    </>
  )
}
