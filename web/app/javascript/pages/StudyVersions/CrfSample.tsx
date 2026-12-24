// CRF 見本・aCRF（CDASH）の画面（DS-03 決定 11。2026-12-13 のユーザーの決定）: 版の「出力」→「CRF 見本・aCRF…」の窓が新しいタブで開く。
// 入力画面・フォームのプレビューと同じ部品（ItemField・LogRows）で、選んだフォームを空の値で描く（入れた値は使わない）。サーバは同じ画面の
// HTML をヘッドレス Chromium で PDF にする（StudyVersionsController#crf_sample。描き終わると <html data-crf-ready> を付ける）。
// - 表紙（試験・プロトコル・スペック版・EDC の版・出力日時。URS-CRF-013）、Visit × フォーム表、フォームごとに改ページ（A4。印刷の CSS）。
//   ページの下の欄は、左にロゴと試験・プロトコル、中央にページ番号、右に文書名
// - 表示条件のある項目も出して条件を添え、自動計算の項目には計算の式を添える。選択欄（ドロップダウン）の項目には選択肢の一覧を添える
// - ログ形式のグループは 1 行目を開いた形で出し、行を足せることを添える（行のしぼり込みの帯は見本では意味がないので隠す）
// - aCRF（kind: cdash）: 項目の右に CDASH の変数、右上・グループの見出しの右に値が出るデータセットの注釈、選択肢の後ろに入力される
//   コード。使用終了の要素は灰色と注記で残す（見本は使用終了の要素を省く。サーバが外して渡す）
import { Head } from "@inertiajs/react"
import { Alert, Badge, Box, Button, Group, Stack, Table, Text, Title } from "@mantine/core"
import { IconPlus, IconPrinter } from "@tabler/icons-react"
import { useEffect, type ReactNode } from "react"
import { ItemField, singleChoiceControl } from "@/components/form/ItemField"
import { LogRows, summaryItems, type LogRow } from "@/components/form/LogRows"
import { useT } from "@/lib/i18n"
import type { FormDef, GroupDef, ItemDef } from "@/types/data_capture"
import { NAVY } from "@/theme"

type Note = { cdash?: string; show_if?: string; derivation?: string; retired?: string }
type SampleForm = {
  definition: FormDef
  visits: { name: string | null; retired: boolean }[]
  datasets: Record<string, string> // 項目グループ OID → 値が出るデータセット（aCRF だけ。DS-12 6.1）
  retired: string | null
  notes: Record<string, Note>
}
type Mark = "on" | "retired" | null
export type CrfSampleProps = {
  kind: "blank" | "cdash"
  title: string
  study_name: string | null
  cover: { label: string; value: string }[]
  footer: { left: string; right: string; logo: string } // logo: 左下のロゴ（高さを決めた SVG の data URI）
  soa: {
    visits: { oid: string; name: string | null; retired: boolean }[]
    rows: { oid: string; name: string | null; retired: boolean; cells: Mark[] }[]
  }
  forms: SampleForm[]
}

const openAll = () => true
const noop = () => undefined

// CSS の文字列（ページの下の欄）。\ と " を逃がし、改行は空白にする
export function cssString(s: string): string {
  return `"${s.replace(/\\/g, "\\\\").replace(/"/g, '\\"').replace(/[\r\n]+/g, " ")}"`
}

function printCss(footer: CrfSampleProps["footer"]): string {
  return `
@page { size: A4; margin: 14mm 12mm 16mm 12mm;
  @bottom-left { content: url(${cssString(footer.logo)}) "\\2003" ${cssString(footer.left)}; font-size: 7.5pt; color: #444; vertical-align: bottom; }
  @bottom-center { content: counter(page) " / " counter(pages); font-size: 7.5pt; vertical-align: bottom; }
  @bottom-right { content: ${cssString(footer.right)}; font-size: 7.5pt; color: #444; vertical-align: bottom; } }
.crf-item { break-inside: avoid; }
[data-testid^="crf-rows-bar-"] { display: none !important; }
.crf-ann { display: inline-block; font-size: 15px; line-height: 1.45; padding: 0 7px; border: 1px solid #a6d1ee; border-radius: 3px;
  background: #e3f4fd; color: #0b3a8c; font-style: italic; font-weight: 600; overflow-wrap: break-word;
  -webkit-print-color-adjust: exact; print-color-adjust: exact; }
@media screen {
  body { background: #e9ecef; }
  .crf-sheet { width: 210mm; margin: 16px auto; padding: 14mm 12mm; background: #fff; box-shadow: 0 1px 4px rgba(0, 0, 0, 0.18); }
}
@media print {
  html, body { background: #fff !important; }
  .crf-sheet { padding: 0; margin: 0; background: #fff; }
  .crf-break { break-before: page; }
  .crf-toolbar { display: none !important; }
}`
}

function Bare({ children }: { children: ReactNode }) {
  return <>{children}</>
}

// aCRF の注釈（CDASH の変数・データセット）: 薄い水色の地に濃い青の斜字、ほかの文字より少し大きく（2026-12-13 のユーザーの指示。
// CDASH User Guide の例の CRF に倣う）。変数名の途中では改行しない（2026-12-21 のユーザーの指摘「ECOG101 とかが改行される」。
// 前は overflow-wrap: anywhere で、選択肢の横並びに押されて 1〜2 字ずつ折れた。break-word は 1 語が箱に入りきらないときだけ折る）
function Annotation({ text, testId }: { text: string; testId?: string }) {
  return (
    <span className="crf-ann" data-testid={testId}>
      {text}
    </span>
  )
}

function SampleItem({ form, group, item, cdash }: { form: SampleForm; group: GroupDef; item: ItemDef; cdash: boolean }) {
  const t = useT()
  const note = form.notes[item.oid] ?? {}
  // aCRF は選択肢の後ろに入力されるコードを付け、使用終了の選択肢も（使用終了）を付けて出す（ItemField は使用終了の選択肢を出さないため）
  const shownItem: ItemDef =
    cdash && item.choices
      ? {
          ...item,
          choices: item.choices.map((c) => ({
            code: c.code,
            label: `${c.label ?? c.code} (${c.code})${c.retired ? t("study_build.crf_sample.retired_mark") : ""}`,
            retired: false,
          })),
        }
      : item
  const choices = shownItem.choices ?? []
  const select = item.data_type === "single_choice" && singleChoiceControl(shownItem, choices) === "select"
  const lines = [
    note.show_if && t("study_build.crf_sample.show_if", { text: note.show_if }),
    note.derivation && t("study_build.crf_sample.derivation", { text: note.derivation }),
    select && t("study_build.crf_sample.choices", { list: choices.map((c) => c.label ?? c.code).join(" / ") }),
    note.retired,
  ].filter((x): x is string => Boolean(x))
  const key = `${form.definition.oid}.${group.oid}.${item.oid}`
  return (
    <Group className="crf-item" align="flex-start" wrap="nowrap" gap="md" data-testid={`crf-item-${form.definition.oid}.${item.oid}`}>
      <Stack gap={4} style={{ flex: "1 1 auto", minWidth: 0 }}>
        <ItemField
          item={shownItem}
          value={null}
          notDone={false}
          draft={undefined}
          stored={undefined}
          reasonRequired={false}
          derivedValue={item.derivation ? null : undefined}
          hiddenWithValue={false}
          readOnly={false}
          testId={`crf-${key}`}
          onChange={noop}
        />
        {lines.map((line) => (
          <Text key={line} size="xs" c="dimmed" style={{ whiteSpace: "pre-wrap" }}>
            {line}
          </Text>
        ))}
      </Stack>
      {cdash && note.cdash && (
        // 注釈の箱は縮めない（入力欄の側が縮む）。幅は最大で行の 45%、超える長さは語の切れ目で折る
        <Box pt={2} style={{ flex: "0 0 auto", maxWidth: "45%" }} data-testid={`crf-ann-${form.definition.oid}.${item.oid}`}>
          <Annotation text={note.cdash} />
        </Box>
      )}
    </Group>
  )
}

function SampleForm({ form, cdash }: { form: SampleForm; cdash: boolean }) {
  const t = useT()
  const def = form.definition
  // aCRF のデータセットの注釈: フォーム OID のデータセット（繰り返さない項目グループ・繰り返すグループだけが 1 つ）は右上に、
  // それ以外（繰り返すグループが複数・繰り返さないグループと一緒）はグループの見出しの右に出す（見本ではサーバが空で渡す）
  const datasets = form.datasets
  const formDataset = Object.values(datasets).includes(def.oid) ? def.oid : null
  const groupDataset = (g: GroupDef) => (datasets[g.oid] && datasets[g.oid] !== def.oid ? datasets[g.oid] : null)
  const fields = (g: GroupDef) => (
    <Stack gap="md">
      {g.items.map((item) => (
        <SampleItem key={item.oid} form={form} group={g} item={item} cdash={cdash} />
      ))}
    </Stack>
  )
  // ログ形式は入力画面と同じ行の一覧（LogRows）で、1 行目を開いた形
  const firstRow = (g: GroupDef): LogRow => ({
    id: "1",
    title: t("study_build.crf_sample.row"),
    summary: summaryItems(g).map(() => "—"),
    queries: 0,
    problems: 0,
    missing: 0,
    unsaved: false,
    removed: false,
    search: "",
    body: fields(g),
  })
  const visits = form.visits.map((v) => `${v.name ?? ""}${v.retired ? t("study_build.crf_sample.retired_mark") : ""}`)
  return (
    <section className="crf-sheet crf-break" data-testid={`crf-form-${def.oid}`}>
      <Stack gap="md">
        <Box pb={6} style={{ borderBottom: `2px solid ${NAVY}` }}>
          <Group justify="space-between" align="flex-end" wrap="nowrap">
            <Title order={3} c="navy.6">
              {def.name ?? def.oid}
            </Title>
            {formDataset ? (
              <Annotation text={formDataset} testId={`crf-dataset-${def.oid}`} />
            ) : (
              <Text size="sm" c="dimmed">
                {def.oid}
              </Text>
            )}
          </Group>
          <Text size="xs" c="dimmed">
            {visits.length > 0
              ? t("study_build.crf_sample.visits", { list: visits.join(t("study_build.crf_sample.visits_sep")) })
              : t("study_build.crf_sample.no_visits")}
          </Text>
        </Box>
        {form.retired && (
          <Alert color="gray" variant="light" py={6}>
            {form.retired}
          </Alert>
        )}
        {def.instructions && (
          <Text size="sm" style={{ whiteSpace: "pre-wrap" }}>
            {def.instructions}
          </Text>
        )}
        {def.groups.map((g) => (
          <Stack key={g.oid} gap="xs" data-testid={`crf-group-${def.oid}.${g.oid}`}>
            {(g.label || groupDataset(g)) && (
              <Group justify="space-between" wrap="nowrap">
                <Text fw={600}>{g.label}</Text>
                {groupDataset(g) && <Annotation text={groupDataset(g)!} testId={`crf-dataset-${def.oid}.${g.oid}`} />}
              </Group>
            )}
            {g.repeating ? (
              <>
                <Text size="xs" c="dimmed">
                  {t("study_build.crf_sample.repeating")}
                </Text>
                <LogRows group={g.oid} rows={[firstRow(g)]} withQueries={false} initiallyOpen={openAll} testIdPrefix="crf-" />
                <div>
                  <Button size="xs" variant="default" leftSection={<IconPlus size={14} />} tabIndex={-1}>
                    {t("study_build.crf_sample.add_row")}
                  </Button>
                </div>
              </>
            ) : (
              fields(g)
            )}
          </Stack>
        ))}
      </Stack>
    </section>
  )
}

export default function CrfSample(props: CrfSampleProps) {
  const t = useT()
  const cdash = props.kind === "cdash"
  // 描き終わりの印（サーバの PDF は、これが付くまで待つ）
  useEffect(() => {
    document.documentElement.setAttribute("data-crf-ready", "1")
  }, [])
  return (
    <>
      <Head title={props.title} />
      <style>{printCss(props.footer)}</style>
      <Group className="crf-toolbar" justify="flex-end" px="md" pt="md" style={{ maxWidth: "calc(210mm + 32px)", margin: "0 auto" }}>
        <Button size="xs" variant="default" leftSection={<IconPrinter size={14} />} onClick={() => window.print()} data-testid="crf-print">
          {t("study_build.crf_sample.print")}
        </Button>
      </Group>

      <section className="crf-sheet" data-testid="crf-cover">
        <Stack align="center" gap="lg" pt={60}>
          <Title order={1} c="navy.6">
            {props.title}
          </Title>
          {props.study_name && <Title order={3}>{props.study_name}</Title>}
          <Table withTableBorder withColumnBorders w={420} mt="xl" data-testid="crf-cover-table">
            <Table.Tbody>
              {props.cover.map((r) => (
                <Table.Tr key={r.label}>
                  <Table.Td bg="gray.0" w={140}>
                    {r.label}
                  </Table.Td>
                  <Table.Td>{r.value}</Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
          <Text size="xs" c="dimmed" mt="xl">
            {t("study_build.crf_sample.note")}
          </Text>
          <Stack gap={6} mt="md" align="flex-start" data-testid="crf-legend">
            <Text size="sm" fw={600}>
              {t("study_build.crf_sample.legend")}
            </Text>
            {cdash && (
              <>
                <Group gap="xs">
                  <Annotation text="DSSTDAT" />
                  <Text size="xs">{t("study_build.crf_sample.legend_cdash")}</Text>
                </Group>
                <Group gap="xs">
                  <Annotation text="IC" />
                  <Text size="xs">{t("study_build.crf_sample.legend_dataset")}</Text>
                </Group>
                <Text size="xs">{t("study_build.crf_sample.legend_code")}</Text>
                <Group gap="xs">
                  <Badge variant="light" color="gray" size="xs">
                    {t("form.retired_item")}
                  </Badge>
                  <Text size="xs">{t("study_build.crf_sample.legend_retired")}</Text>
                </Group>
              </>
            )}
            <Text size="xs">{t("study_build.crf_sample.legend_show_if")}</Text>
          </Stack>
        </Stack>
      </section>

      <section className="crf-sheet crf-break" data-testid="crf-soa">
        <Title order={3} c="navy.6" mb="md">
          {t("study_build.crf_sample.soa")}
        </Title>
        <Table withTableBorder withColumnBorders fz="xs" verticalSpacing={4}>
          <Table.Thead>
            <Table.Tr>
              <Table.Th>{t("study_build.crf_sample.form")}</Table.Th>
              {props.soa.visits.map((v) => (
                <Table.Th key={v.oid} ta="center" c={v.retired ? "dimmed" : undefined}>
                  {v.name ?? v.oid}
                  {v.retired ? t("study_build.crf_sample.retired_mark") : ""}
                </Table.Th>
              ))}
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {props.soa.rows.map((r) => (
              <Table.Tr key={r.oid} data-testid={`crf-soa-${r.oid}`}>
                <Table.Td c={r.retired ? "dimmed" : undefined}>
                  {r.name ?? r.oid} ({r.oid}){r.retired ? t("study_build.crf_sample.retired_mark") : ""}
                </Table.Td>
                {r.cells.map((m, i) => (
                  <Table.Td key={props.soa.visits[i].oid} ta="center" c={m === "retired" ? "dimmed" : undefined}>
                    {m === "on" ? "●" : m === "retired" ? "(●)" : ""}
                  </Table.Td>
                ))}
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      </section>

      {props.forms.map((f) => (
        <SampleForm key={f.definition.oid} form={f} cdash={cdash} />
      ))}
    </>
  )
}

CrfSample.layout = Bare
