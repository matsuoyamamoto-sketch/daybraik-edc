// ビューアーの「フォーム」（DS-03 決定 7）: 左にフォームの一覧、右に選んだフォームの項目の表（CRF 仕様書の項目定義と同じ並び）。
// 画面編集ができるときは、フォームの見出しと項目の行に「編集」を出す（EditButton）。見出しの「プレビュー」は入力画面と同じ形の窓を開く
// （FormPreview。すべての版。DS-03 11 章）。SDTM の注釈の列とフォームのドメインは出さない（2026-12-13 のユーザーの指示。SDTM 周りは
// EDC と別のシステムで扱う）
// 一覧の上の「症例」の枠の「症例情報」（SUBJECTS）を押すと、出力の症例の表の列と値の出どころを、フォームの項目の表と同じ形で出す
// （2026-12-17 のユーザーの要望。DS-12 6.5）。各フォームの項目の上には、出力が自動で付ける共通の列（DS-12 6.2）を同じ形の表で出す
import { Badge, Card, Code, Collapse, Grid, Group, NavLink, ScrollArea, Stack, Table, Text, Title, UnstyledButton } from "@mantine/core"
import { IconChevronDown, IconChevronRight } from "@tabler/icons-react"
import { useState } from "react"
import EditButton from "@/components/spec/EditButton"
import FormPreviewButton from "@/components/spec/FormPreview"
import Expr from "@/components/spec/Expr"
import { useT } from "@/lib/i18n"
import type { SpecExportColumn, SpecForm, SpecItem } from "@/types/spec_view"

// 症例の表を選んだ印（フォーム OID に SUBJECTS は使えない。spec_lint）
const SUBJECTS = "SUBJECTS"

// 出力の列の表（症例情報と各フォームの共通の列で同じ形。フォームの項目の表に合わせた No・項目・データ型・値の出どころ）
function ExportColumnsTable({ columns, testid, rowPrefix }: { columns: SpecExportColumn[]; testid: string; rowPrefix: string }) {
  const t = useT()
  const k = (key: string, values?: Record<string, string | number>) => t(`study_build.viewer.subjects.${key}`, values)
  return (
    <Table.ScrollContainer minWidth={960}>
      <Table verticalSpacing={6} withTableBorder data-testid={testid}>
        <Table.Thead>
          <Table.Tr>
            <Table.Th w={40}>No</Table.Th>
            <Table.Th w={260}>{t("study_build.viewer.item")}</Table.Th>
            <Table.Th w={220}>{t("study_build.viewer.data_type")}</Table.Th>
            <Table.Th>{k("source")}</Table.Th>
          </Table.Tr>
        </Table.Thead>
        <Table.Tbody>
          {columns.map((c, i) => (
            <Table.Tr key={c.name} data-testid={`${rowPrefix}-${c.name}`}>
              <Table.Td>{i + 1}</Table.Td>
              <Table.Td>
                <Text size="sm" fw={600}>
                  {c.label}
                </Text>
                <Code fz="xs">{c.name}</Code>
                {c.rand && (
                  <Group gap={4}>
                    <Badge size="xs" variant="light">
                      {k("rand")}
                    </Badge>
                  </Group>
                )}
              </Table.Td>
              <Table.Td>
                <Stack gap={0}>
                  <Text size="sm">{c.data_type}</Text>
                  {c.codelist && (
                    <Text size="xs">
                      <Code fz="xs">{c.codelist.oid}</Code> {c.codelist.name}
                    </Text>
                  )}
                  <Text size="xs" c="dimmed">
                    {c.length_text ?? (c.length == null ? k("length_auto") : k("length", { n: c.length }))}
                  </Text>
                </Stack>
              </Table.Td>
              <Table.Td>
                <Text size="sm">{c.source}</Text>
              </Table.Td>
            </Table.Tr>
          ))}
        </Table.Tbody>
      </Table>
    </Table.ScrollContainer>
  )
}

function SubjectsDetail({ columns }: { columns: SpecExportColumn[] }) {
  const t = useT()
  const k = (key: string) => t(`study_build.viewer.subjects.${key}`)
  return (
    <Stack gap="md" data-testid="spec-subjects">
      <div>
        <Title order={3} size="h4">
          <Code fz="md">{SUBJECTS}</Code> {k("form_name")}
        </Title>
        <Text size="sm" c="dimmed">
          {k("intro")}
        </Text>
        {columns.some((c) => c.rand) && (
          <Text size="sm" mt={4} data-testid="spec-subjects-rand-note">
            {k("rand_note")}
          </Text>
        )}
      </div>
      <ExportColumnsTable columns={columns} testid="spec-subject-items" rowPrefix="spec-subject" />
    </Stack>
  )
}

// フォームの共通の列（出力が自動で付ける列。DS-12 6.2。2026-12-17 のユーザーの決定「各フォームの項目の上に」「開いたり閉じたり
// できて、既定は閉じる」）。開いた状態はフォームを切り替えても残す
function CommonColumns({ form }: { form: SpecForm }) {
  const t = useT()
  const [open, setOpen] = useState(false)
  if (form.common.length === 0) return null
  return (
    <Stack gap={4} data-testid="spec-common">
      <UnstyledButton onClick={() => setOpen((v) => !v)} aria-expanded={open} data-testid="spec-common-toggle">
        <Group gap={6} wrap="nowrap">
          {open ? <IconChevronDown size={16} /> : <IconChevronRight size={16} />}
          <Text fw={600}>{t("study_build.viewer.common.title")}</Text>
          <Text size="sm" c="dimmed">
            {t("study_build.viewer.common.count", { n: form.common.length })}
          </Text>
        </Group>
      </UnstyledButton>
      <Collapse expanded={open}>
        <Stack gap={4}>
          <Text size="sm" c="dimmed">
            {t("study_build.viewer.common.intro", { datasets: form.datasets.join(t("study_build.viewer.common.separator")) })}
          </Text>
          <ExportColumnsTable columns={form.common} testid="spec-common-items" rowPrefix="spec-common" />
        </Stack>
      </Collapse>
    </Stack>
  )
}

function ItemFlags({ item }: { item: SpecItem }) {
  const t = useT()
  return (
    <Group gap={4}>
      {item.required && (
        <Badge size="xs" variant="light">
          {t("study_build.viewer.required")}
        </Badge>
      )}
      {item.identifiable && (
        <Badge size="xs" variant="light" color="grape">
          {t("study_build.viewer.identifiable")}
        </Badge>
      )}
      {item.sdv && (
        <Badge size="xs" variant="light" color="teal">
          SDV
        </Badge>
      )}
      {item.origin === "ai" && (
        <Badge size="xs" variant="light" color="orange">
          {t("study_build.viewer.origin_ai")}
        </Badge>
      )}
      {item.cutoff && (
        <Badge size="xs" variant="light" color="indigo" data-testid={`spec-cutoff-${item.key}`}>
          {t(item.cutoff.kind === "date" ? "study_build.viewer.cutoff_date" : "study_build.viewer.cutoff_end")}
        </Badge>
      )}
    </Group>
  )
}

function DataType({ item }: { item: SpecItem }) {
  const t = useT()
  const size = [
    item.length && `${t("study_build.viewer.length")} ${item.length}`,
    item.digits != null && `${t("study_build.viewer.digits")} ${item.digits}`,
  ]
    .filter(Boolean)
    .join(" / ")
  return (
    <Stack gap={0}>
      <Text size="sm">{item.data_type}</Text>
      {item.codelist && (
        <Text size="xs">
          <Code fz="xs">{item.codelist.oid}</Code> {item.codelist.name}
        </Text>
      )}
      {[size, item.unit, item.range && `${t("study_build.viewer.range")} ${item.range}`].filter(Boolean).map((s) => (
        <Text key={String(s)} size="xs" c="dimmed">
          {s}
        </Text>
      ))}
      <Text size="xs" c="dimmed">
        {t("study_build.viewer.control")}: {item.control}
      </Text>
    </Stack>
  )
}

function FormDetail({ form, previewUrl }: { form: SpecForm; previewUrl: string }) {
  const t = useT()
  let no = 0
  return (
    <Stack gap="md" data-testid="spec-form">
      <div>
        <Group gap="xs">
          <Title order={3} size="h4">
            <Code fz="md">{form.oid}</Code> {form.name}
          </Title>
          <EditButton elementKey={`form:${form.oid}`} name={form.name} />
          <FormPreviewButton url={`${previewUrl}/${encodeURIComponent(form.oid)}`} name={form.name} />
        </Group>
        <Text size="sm" c="dimmed">
          {[
            form.visits.length > 0 && `${t("study_build.viewer.used_in")}: ${form.visits.join(t("common.comma"))}`,
            form.source && `${t("study_build.viewer.source")}: ${form.source}`,
          ]
            .filter(Boolean)
            .join("　")}
        </Text>
        {form.instructions && (
          <Text size="sm" mt={4} style={{ whiteSpace: "pre-wrap" }}>
            {t("study_build.viewer.instructions")}: {form.instructions}
          </Text>
        )}
        {form.retired && (
          <Text size="sm" c="red.8">
            {t("study_build.viewer.retired")}: {form.retired}
          </Text>
        )}
      </div>
      <CommonColumns form={form} />
      {form.groups.map((g) => (
        <Stack key={g.oid} gap={4}>
          <Group gap="xs">
            <Code>{g.oid}</Code>
            {g.label && <Text fw={600}>{g.label}</Text>}
            {g.repeating && (
              <Badge size="sm" variant="outline">
                {t("study_build.viewer.group_repeating")}
              </Badge>
            )}
            {g.summary && (
              <Text size="sm" c="dimmed" data-testid={`spec-summary-${g.oid}`}>
                {t(g.summary_default ? "study_build.viewer.group_summary_default" : "study_build.viewer.group_summary", {
                  items: g.summary,
                })}
              </Text>
            )}
          </Group>
          <Table.ScrollContainer minWidth={960}>
            <Table verticalSpacing={6} withTableBorder data-testid="spec-items">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={40}>No</Table.Th>
                  <Table.Th w={260}>{t("study_build.viewer.item")}</Table.Th>
                  <Table.Th w={220}>{t("study_build.viewer.data_type")}</Table.Th>
                  <Table.Th>
                    {t("study_build.viewer.show_if")}
                    {t("common.dot")}
                    {t("study_build.viewer.derivation")}
                  </Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {g.items.map((it) => {
                  no += 1
                  return (
                    <Table.Tr key={it.oid} opacity={it.retired ? 0.55 : 1} data-testid={`spec-item-${it.key}`}>
                      <Table.Td>{no}</Table.Td>
                      <Table.Td>
                        <Group gap={4} justify="space-between" wrap="nowrap" align="flex-start">
                          <Text size="sm" fw={600}>
                            {it.label}
                          </Text>
                          <EditButton elementKey={`item:${it.key}`} name={it.label} />
                        </Group>
                        <Code fz="xs">{it.oid}</Code>
                        <ItemFlags item={it} />
                        {it.cutoff?.detail && (
                          <Text size="xs" c="indigo.8" data-testid={`spec-cutoff-detail-${it.key}`}>
                            {it.cutoff.detail}
                          </Text>
                        )}
                        <Text size="xs" c="dimmed">
                          {t("study_build.viewer.ai_exposure")}: {it.ai_exposure}
                        </Text>
                        {it.help && (
                          <Text size="xs" c="dimmed">
                            {t("study_build.viewer.help")}: {it.help}
                          </Text>
                        )}
                        {it.retired && (
                          <Text size="xs" c="red.8">
                            {t("study_build.viewer.retired")}: {it.retired}
                          </Text>
                        )}
                      </Table.Td>
                      <Table.Td>
                        <DataType item={it} />
                      </Table.Td>
                      <Table.Td>
                        <Stack gap={6}>
                          <Expr value={it.show_if} label={t("study_build.viewer.show_if")} />
                          <Expr value={it.derivation} label={t("study_build.viewer.derivation")} />
                        </Stack>
                      </Table.Td>
                    </Table.Tr>
                  )
                })}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
        </Stack>
      ))}
    </Stack>
  )
}

export default function SpecForms({
  forms,
  subjects,
  previewUrl,
}: {
  forms: SpecForm[]
  subjects: SpecExportColumn[]
  previewUrl: string
}) {
  const t = useT()
  const [current, setCurrent] = useState(forms[0]?.oid ?? "")
  const form = forms.find((f) => f.oid === current)
  if (forms.length === 0) return <Text c="dimmed">{t("study_build.viewer.none")}</Text>
  return (
    <Grid gap="md">
      <Grid.Col span={{ base: 12, md: 3 }}>
        <Card withBorder padding="xs" mb="md" data-testid="spec-subjects-box">
          <Text size="sm" fw={600} px="xs" pb={4}>
            {t("study_build.viewer.subjects.box")}
          </Text>
          <NavLink
            active={current === SUBJECTS}
            onClick={() => setCurrent(SUBJECTS)}
            label={t("study_build.viewer.subjects.form_name")}
            description={SUBJECTS}
            data-testid="spec-subjects-nav"
          />
        </Card>
        <Card withBorder padding="xs">
          <Text size="sm" fw={600} px="xs" pb={4}>
            {t("study_build.viewer.form_count", { count: forms.length })}
          </Text>
          <ScrollArea.Autosize mah={640}>
            {forms.map((f) => (
              <NavLink
                key={f.oid}
                active={f.oid === current}
                onClick={() => setCurrent(f.oid)}
                label={f.name}
                description={f.oid}
                opacity={f.retired ? 0.55 : 1}
                data-testid={`spec-form-${f.oid}`}
              />
            ))}
          </ScrollArea.Autosize>
        </Card>
      </Grid.Col>
      <Grid.Col span={{ base: 12, md: 9 }}>
        <Card withBorder padding="lg">
          {current === SUBJECTS ? <SubjectsDetail columns={subjects} /> : form && <FormDetail form={form} previewUrl={previewUrl} />}
        </Card>
      </Grid.Col>
    </Grid>
  )
}
