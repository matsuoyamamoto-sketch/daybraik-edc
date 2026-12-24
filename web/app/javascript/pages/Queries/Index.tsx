// クエリ一覧（DS-07 11 章）。状態・施設・発行元・フォーム・症例番号・経過日数で絞り込み、CSV で書き出す。
// 行を選ぶと右にやりとりのパネル（決定 13）。初めの絞り込みは、発行者側は確認待ち（回答済み）、施設は未回答
// 段階 24-4（2026-12-21 のユーザーの選択）: 絞り込みは状態・施設・症例番号を 1 行に、発行元・フォーム・経過日数は「詳細な絞り込み」で
// たたむ（どれかで絞っていれば開いておく）。パネルを開いている間は、入力画面と同じ幅の条件で表を左に寄せてパネルと横に並べる
// 段階 24-5: 番号の列を横に送っても止める（横に並べて表が狭くなったとき、どのクエリの行かを見失わない）。状態のほかで絞っていれば、
// 絞り込みの行にも「絞り込みを解除」
import { router } from "@inertiajs/react"
import { Badge, Box, Button, Card, Collapse, Group, NumberInput, Pagination, Select, Table, Text, TextInput } from "@mantine/core"
import { IconAdjustmentsHorizontal, IconChevronDown, IconChevronUp, IconDownload, IconFilter, IconFilterOff } from "@tabler/icons-react"
import { useState } from "react"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import QueryPanel, { QUERY_PANEL_WIDTH, QUERY_STATUS_COLORS } from "@/components/queries/QueryPanel"
import QueryTabs from "@/components/queries/QueryTabs"
import { useQuerySplit } from "@/hooks/useQuerySplit"
import { useT } from "@/lib/i18n"
import type { QueriesIndexProps, QueryPanelTarget } from "@/types/queries"

export default function QueriesIndex({ tabs, filters, options, list, open_query, urls }: QueriesIndexProps) {
  const t = useT()
  const [form, setForm] = useState(filters)
  const [target, setTarget] = useState<QueryPanelTarget | null>(open_query ? { kind: "query", id: open_query } : null)
  const set = (key: keyof typeof form) => (value: string | null) => setForm((f) => ({ ...f, [key]: value ?? undefined }))
  const visit = (next: typeof form, page = 1) => {
    const data = Object.fromEntries(Object.entries({ ...next, page: page > 1 ? String(page) : undefined }).filter(([, v]) => v))
    router.get(urls.index, data, { preserveState: true, preserveScroll: page > 1 })
  }
  const pages = Math.max(1, Math.ceil(list.total / list.per_page))
  // 状態のほかの絞り込みがあるか（0 件のときに「絞り込みを解除」を出す。状態は初めの絞り込みに戻る）
  const narrowed = Boolean(filters.site || filters.origin || filters.form || filters.subject || filters.min_age)
  // 詳細な絞り込み（発行元・フォーム・経過日数）: そのどれかで絞っていれば開いておく。たたんでいる間も、入れた数をボタンに出す
  const [more, setMore] = useState(Boolean(filters.origin || filters.form || filters.min_age))
  const moreCount = [form.origin, form.form, form.min_age].filter(Boolean).length
  const split = useQuerySplit(target !== null)

  return (
    <Box mr={split ? QUERY_PANEL_WIDTH : undefined} data-query-split={split || undefined} className="edc-query-split">
      <PageHeader
        title={t("queries.title")}
        description={t("queries.intro")}
        actions={
          <Button component="a" href={urls.csv} variant="default" leftSection={<IconDownload size={16} />}>
            {t("queries.index.csv")}
          </Button>
        }
      />
      <QueryTabs tabs={tabs} />
      <Card withBorder mb="md">
        <form
          onSubmit={(e) => {
            e.preventDefault()
            visit(form)
          }}
        >
          <Group align="flex-end" gap="sm">
            <Select label={t("queries.index.status")} data={options.statuses} value={form.status} onChange={set("status")} allowDeselect={false} w={200} />
            <Select label={t("queries.index.site")} data={options.sites} value={form.site ?? null} onChange={set("site")} clearable searchable w={200} />
            <TextInput
              label={t("queries.index.subject")}
              placeholder={t("queries.index.subject_placeholder")}
              value={form.subject ?? ""}
              onChange={(e) => set("subject")(e.currentTarget.value)}
              w={140}
            />
            <Button type="submit" leftSection={<IconFilter size={16} />} variant="light">
              {t("queries.index.search")}
            </Button>
            <Button
              variant="subtle"
              color="gray"
              leftSection={<IconAdjustmentsHorizontal size={16} />}
              rightSection={more ? <IconChevronUp size={14} /> : <IconChevronDown size={14} />}
              onClick={() => setMore((m) => !m)}
              aria-expanded={more}
              aria-controls="queries-more-filters"
              data-testid="queries-more-toggle"
            >
              {t("queries.index.more_filters")}
              {moreCount > 0 && (
                <Badge size="xs" circle ml={6} data-testid="queries-more-count">
                  {moreCount}
                </Badge>
              )}
            </Button>
            {narrowed && (
              <Button
                variant="subtle"
                color="gray"
                leftSection={<IconFilterOff size={16} />}
                onClick={() => router.get(urls.index)}
                data-testid="queries-clear-inline"
              >
                {t("queries.index.clear_filters")}
              </Button>
            )}
          </Group>
          <Collapse expanded={more} id="queries-more-filters" data-testid="queries-more-filters">
            <Group align="flex-end" gap="sm" pt="sm">
              <Select label={t("queries.index.origin")} data={options.origins} value={form.origin ?? null} onChange={set("origin")} clearable w={150} />
              <Select label={t("queries.index.form")} data={options.forms} value={form.form ?? null} onChange={set("form")} clearable searchable w={200} />
              <NumberInput
                label={t("queries.index.min_age")}
                placeholder={t("queries.index.min_age_placeholder")}
                value={form.min_age ?? ""}
                onChange={(v) => set("min_age")(v === "" ? null : String(v))}
                min={1}
                allowDecimal={false}
                hideControls
                w={120}
              />
            </Group>
          </Collapse>
        </form>
      </Card>
      <Card withBorder padding={0}>
        <Group justify="space-between" px="md" py="xs">
          <Text size="sm" c="dimmed">
            {t("queries.index.total", { n: list.total })}
          </Text>
        </Group>
        {list.rows.length === 0 ? (
          <EmptyState
            action={
              narrowed && (
                <Button variant="default" size="xs" onClick={() => router.get(urls.index)} data-testid="queries-clear-filters">
                  {t("queries.index.clear_filters")}
                </Button>
              )
            }
          >
            {t("queries.index.empty")}
          </EmptyState>
        ) : (
          // 横に並べている間は表の幅を窓の左に収める（はみ出す分は横に送る）
          <Table.ScrollContainer minWidth={split ? 600 : 900}>
            <Table highlightOnHover verticalSpacing="xs" className="edc-badge-full edc-sticky-first" data-testid="queries">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={90}>{t("queries.index.col_label")}</Table.Th>
                  <Table.Th w={110}>{t("queries.index.col_subject")}</Table.Th>
                  <Table.Th w={260}>{t("queries.index.col_target")}</Table.Th>
                  <Table.Th>{t("queries.index.col_text")}</Table.Th>
                  <Table.Th w={100}>{t("queries.index.col_origin")}</Table.Th>
                  <Table.Th w={110}>{t("queries.index.col_status")}</Table.Th>
                  <Table.Th w={70} ta="right" style={{ whiteSpace: "nowrap" }}>
                    {t("queries.index.col_age")}
                  </Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {list.rows.map((q) => (
                  <Table.Tr
                    key={q.id}
                    onClick={() => setTarget({ kind: "query", id: q.id })}
                    style={{ cursor: "pointer" }}
                    className={target?.kind === "query" && target.id === q.id ? "edc-row-selected" : undefined}
                    data-testid={`query-row-${q.id}`}
                  >
                    <Table.Td fw={600}>{q.label}</Table.Td>
                    <Table.Td>
                      <Text size="sm" className="edc-num">
                        {q.subject_no}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">
                        {q.event}
                        {t("common.dot_wide")}
                        {q.form}
                      </Text>
                      <Text size="xs" c="dimmed">
                        {q.item}
                        {q.row > 1 ? `${t("common.dot_wide")}${t("queries.index.row", { n: q.row })}` : ""}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm" lineClamp={2}>
                        {q.text}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      <Badge color="gray" variant="outline" size="sm">
                        {q.origin_label}
                      </Badge>
                    </Table.Td>
                    <Table.Td>
                      <Badge color={QUERY_STATUS_COLORS[q.status] ?? "gray"} variant="light">
                        {q.status_label}
                      </Badge>
                    </Table.Td>
                    <Table.Td ta="right" className="edc-num">
                      {t("queries.index.age_days", { n: q.age_days })}
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
        )}
        {pages > 1 && (
          <Group justify="center" p="sm">
            <Pagination total={pages} value={list.page} onChange={(p) => visit(filters, p)} />
          </Group>
        )}
      </Card>
      <QueryPanel target={target} threadsUrl={urls.threads} showFormLink onClose={() => setTarget(null)} />
    </Box>
  )
}
