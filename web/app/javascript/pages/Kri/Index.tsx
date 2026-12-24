// KRI（DS-12 10 章、URS-AI-007。15-7）: 施設ごとの集計値と試験の中央値を並べる。色や閾値は付けない（決定 27）。
// 列の見出しを押すと並べ替える（値のない施設はいつも最後）。基準日は利用者のタイムゾーンの今日・猶予日数は 7 日で固定
// （2026-12-17 のユーザーの決定。決定 31）。CSV は出力の画面の種類「KRI」だけから出す（ここには依頼のボタンを置かない）。
// 指標の列は見出し（折り返した行も）・値・中央値を中央に揃える（2026-12-17 の依頼「数字の位置とラベルがずれてて見ずらい」）。
// 段階 24-3: 施設の列と見出しの行を止め、中央値の行を見出しの地と上の太い線で分け、指標の見出しにマウスを重ねると定義を出し、
// マウスを重ねた行に色を付ける（色や閾値は付けないまま）
// 段階 24-4: 中央値の行（tfoot）を表の下に止める（施設が多くても、いつも中央値と比べられる）
import { Link } from "@inertiajs/react"
import { Anchor, Card, Group, Table, Text, Title, Tooltip, UnstyledButton } from "@mantine/core"
import { IconArrowDown, IconArrowUp, IconArrowsSort } from "@tabler/icons-react"
import { useMemo, useState } from "react"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"
import type { KriMetric, KriProps, KriRow } from "@/types/kri"

type Sort = { key: string; dir: "asc" | "desc" }

// 表示の形: 率は %（小数 1 桁）、小数は DB と同じ桁、数（中央値で半端なら小数 1 桁）
export function formatKri(metric: KriMetric, value: number | null | undefined): string {
  if (value === null || value === undefined) return "—"
  if (metric.type === "rate") return `${(value * 100).toFixed(1)}%`
  if (metric.type === "decimal") return value.toFixed(metric.scale ?? 1)
  return Number.isInteger(value) ? value.toLocaleString() : value.toFixed(1)
}

// 並べ替え: 施設番号か指標の値。値のない施設は向きによらず最後、同じ値は施設番号の順
export function sortRows(rows: KriRow[], sort: Sort): KriRow[] {
  const sign = sort.dir === "asc" ? 1 : -1
  return [...rows].sort((a, b) => {
    if (sort.key === "site_code") return sign * a.site_code.localeCompare(b.site_code)
    const x = a.values[sort.key]
    const y = b.values[sort.key]
    if (x === null || x === undefined) return y === null || y === undefined ? a.site_code.localeCompare(b.site_code) : 1
    if (y === null || y === undefined) return -1
    return x === y ? a.site_code.localeCompare(b.site_code) : sign * (x - y)
  })
}

export default function KriIndex({ ref_date, grace_days, metrics, rows, median, exports_url }: KriProps) {
  const t = useT()
  const [sort, setSort] = useState<Sort>({ key: "site_code", dir: "asc" })
  const sorted = useMemo(() => sortRows(rows, sort), [rows, sort])

  const toggle = (key: string) =>
    setSort((s) => (s.key === key ? { key, dir: s.dir === "asc" ? "desc" : "asc" } : { key, dir: key === "site_code" ? "asc" : "desc" }))

  // help: 指標の定義（マウスを重ねたときの吹き出し。下の定義の表と同じ文）
  const header = (key: string, label: string, metric: boolean, help?: string) => {
    const active = sort.key === key
    const Icon = active ? (sort.dir === "asc" ? IconArrowUp : IconArrowDown) : IconArrowsSort
    const button = (
      <UnstyledButton onClick={() => toggle(key)} data-testid={`kri-sort-${key}`}>
        <Group gap={4} wrap="nowrap" justify={metric ? "center" : "flex-start"}>
          <Text size="sm" fw={700} ta={metric ? "center" : undefined}>
            {label}
          </Text>
          <Icon size={14} opacity={active ? 1 : 0.4} />
        </Group>
      </UnstyledButton>
    )
    return (
      <Table.Th key={key} ta={metric ? "center" : undefined} aria-sort={active ? (sort.dir === "asc" ? "ascending" : "descending") : "none"}>
        {help ? (
          <Tooltip label={help} multiline w={320} withArrow openDelay={300}>
            {button}
          </Tooltip>
        ) : (
          button
        )}
      </Table.Th>
    )
  }

  return (
    <>
      <PageHeader title={t("kri.title")} description={t("kri.intro")} />
      <Group justify="space-between" mb="sm" gap="xs">
        <Text size="sm" data-testid="kri-basis">
          {t("kri.basis", { date: ref_date, days: grace_days })}
        </Text>
        {exports_url && (
          <Text size="sm" c="dimmed" data-testid="kri-csv">
            {t("kri.csv")}{" "}
            <Anchor component={Link} href={exports_url} size="sm">
              {t("kri.csv_link")}
            </Anchor>
          </Text>
        )}
      </Group>
      <Card withBorder padding={0} mb="xs">
        {rows.length === 0 ? (
          <EmptyState>
            {t("kri.empty")}
          </EmptyState>
        ) : (
          <Table.ScrollContainer minWidth={1200} type="native" mah="70dvh">
            <Table verticalSpacing="xs" striped highlightOnHover stickyHeader className="edc-sticky-first" data-testid="kri-table">
              <Table.Thead>
                <Table.Tr>
                  {header("site_code", t("kri.site"), false)}
                  {metrics.map((m) => header(m.key, m.label, true, m.help))}
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {sorted.map((r) => (
                  <Table.Tr key={r.site_code} data-testid={`kri-row-${r.site_code}`}>
                    <Table.Td>
                      <Text size="sm" fw={600}>
                        {r.site_code}
                      </Text>
                      <Text size="xs" c="dimmed">
                        {r.name}
                      </Text>
                    </Table.Td>
                    {metrics.map((m) => (
                      <Table.Td key={m.key} ta="center" className="edc-num">
                        {formatKri(m, r.values[m.key])}
                      </Table.Td>
                    ))}
                  </Table.Tr>
                ))}
              </Table.Tbody>
              <Table.Tfoot className="edc-sticky-foot">
                <Table.Tr className="edc-kri-median" data-testid="kri-median">
                  <Table.Th>{t("kri.median")}</Table.Th>
                  {metrics.map((m) => (
                    <Table.Th key={m.key} ta="center" className="edc-num">
                      {m.median ? formatKri(m, median[m.key]) : ""}
                    </Table.Th>
                  ))}
                </Table.Tr>
              </Table.Tfoot>
            </Table>
          </Table.ScrollContainer>
        )}
      </Card>
      <Text size="xs" c="dimmed" mb="lg">
        {t("kri.median_note")}
      </Text>
      <Card withBorder padding={0}>
        <Title order={3} size="h4" px="md" pt="sm">
          {t("kri.definitions")}
        </Title>
        <Table verticalSpacing="xs" data-testid="kri-definitions">
          <Table.Thead>
            <Table.Tr>
              <Table.Th w={240}>{t("kri.metric")}</Table.Th>
              <Table.Th>{t("kri.definition")}</Table.Th>
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {metrics.map((m) => (
              <Table.Tr key={m.key}>
                <Table.Td>{m.label}</Table.Td>
                <Table.Td>{m.help}</Table.Td>
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      </Card>
    </>
  )
}
