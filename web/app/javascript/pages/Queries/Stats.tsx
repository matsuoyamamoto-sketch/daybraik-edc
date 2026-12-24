// クエリの集計（DS-07 10 章、7.3）: 1〜2 個の区分（施設・フォーム・チェック・状態・発行元・経過日数）での件数、施設ごとの
// 回答までの日数（中央値）と再質問の平均、AI の下書きの件数・採用率・却下の理由（下書きを扱う人だけ）。MCP の query_stats と同じ問い合わせ
import { router } from "@inertiajs/react"
import { Badge, Button, Card, Group, MultiSelect, Select, SimpleGrid, Stack, Table, Text, Title } from "@mantine/core"
import { IconFilter } from "@tabler/icons-react"
import { useState } from "react"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import QueryTabs from "@/components/queries/QueryTabs"
import { useT } from "@/lib/i18n"
import type { DraftStatus, QueryStatsProps } from "@/types/queries"

const DRAFT_STATUSES: DraftStatus[] = ["pending", "approved", "edited_approved", "rejected", "expired"]

export default function QueriesStats({ tabs, filters, options, groups, sites, drafts, urls }: QueryStatsProps) {
  const t = useT()
  const [groupBy, setGroupBy] = useState(filters.group_by.split(","))
  const [status, setStatus] = useState(filters.status)
  const total = groups.rows.reduce((sum, r) => sum + r.count, 0)
  const days = (n: number | null) => (n === null ? "—" : t("queries.stats.sites.days", { n }))

  return (
    <>
      <PageHeader title={t("queries.stats.title")} description={t("queries.stats.intro")} />
      <QueryTabs tabs={tabs} />
      <Card withBorder mb="md">
        <form
          onSubmit={(e) => {
            e.preventDefault()
            router.get(urls.stats, { group_by: groupBy.join(","), status }, { preserveState: true })
          }}
        >
          <Group align="flex-end" gap="sm">
            <MultiSelect
              label={t("queries.stats.group_by")}
              data={options.groups}
              value={groupBy}
              onChange={(v) => v.length > 0 && setGroupBy(v)}
              maxValues={2}
              w={320}
              data-testid="stats-group-by"
            />
            <Select label={t("queries.stats.status")} data={options.statuses} value={status} onChange={(v) => v && setStatus(v)} allowDeselect={false} w={200} />
            <Button type="submit" variant="light" leftSection={<IconFilter size={16} />}>
              {t("queries.stats.search")}
            </Button>
          </Group>
        </form>
      </Card>
      <SimpleGrid cols={{ base: 1, lg: 2 }} spacing="md">
        <Card withBorder padding={0}>
          {groups.rows.length === 0 ? (
            <EmptyState>
              {t("queries.stats.empty")}
            </EmptyState>
          ) : (
            <Table verticalSpacing="xs" data-testid="stats-groups">
              <Table.Thead>
                <Table.Tr>
                  {groups.keys.map((k) => (
                    <Table.Th key={k.key}>{k.label}</Table.Th>
                  ))}
                  <Table.Th ta="right" w={90}>
                    {t("queries.stats.count")}
                  </Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {groups.rows.map((r, i) => (
                  <Table.Tr key={i}>
                    {groups.keys.map((k) => (
                      <Table.Td key={k.key}>{r.labels[k.key]}</Table.Td>
                    ))}
                    <Table.Td ta="right" className="edc-num">
                      {r.count}
                    </Table.Td>
                  </Table.Tr>
                ))}
                <Table.Tr>
                  <Table.Td colSpan={groups.keys.length} fw={700}>
                    {t("queries.index.total", { n: total })}
                  </Table.Td>
                  <Table.Td />
                </Table.Tr>
              </Table.Tbody>
            </Table>
          )}
        </Card>
        <Stack gap="md">
          <Card withBorder padding={0}>
            <Title order={3} size="h4" px="md" pt="sm">
              {t("queries.stats.sites.title")}
            </Title>
            <Table verticalSpacing="xs" data-testid="stats-sites">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>{t("queries.stats.sites.site")}</Table.Th>
                  <Table.Th ta="right">{t("queries.stats.sites.total")}</Table.Th>
                  <Table.Th ta="right">{t("queries.stats.sites.open")}</Table.Th>
                  <Table.Th ta="right">{t("queries.stats.sites.answered")}</Table.Th>
                  <Table.Th ta="right">{t("queries.stats.sites.median")}</Table.Th>
                  <Table.Th ta="right">{t("queries.stats.sites.reopen")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {sites.map((s) => (
                  <Table.Tr key={s.site_code}>
                    <Table.Td>{s.site_code}</Table.Td>
                    <Table.Td ta="right" className="edc-num">
                      {s.total}
                    </Table.Td>
                    <Table.Td ta="right" className="edc-num">
                      {s.open}
                    </Table.Td>
                    <Table.Td ta="right" className="edc-num">
                      {s.answered}
                    </Table.Td>
                    <Table.Td ta="right" className="edc-num">
                      {days(s.median_answer_days)}
                    </Table.Td>
                    <Table.Td ta="right" className="edc-num">
                      {s.avg_reopen ?? "—"}
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Card>
          {drafts && (
            <Card withBorder data-testid="stats-drafts">
              <Title order={3} size="h4" mb="xs">
                {t("queries.stats.drafts.title")}
              </Title>
              <Group gap="xs" mb="xs">
                {DRAFT_STATUSES.map((s) => (
                  <Badge key={s} variant="light" color={s === "pending" ? "violet" : "gray"}>
                    {t(`queries.drafts.statuses.${s}`)} {drafts.counts[s]}
                  </Badge>
                ))}
              </Group>
              <Group gap="lg">
                <Text size="sm">
                  {t("queries.stats.drafts.adoption_rate")}:{" "}
                  <b data-testid="stats-adoption">
                    {drafts.counts.adoption_rate === null ? "—" : `${Math.round(drafts.counts.adoption_rate * 1000) / 10}%`}
                  </b>
                </Text>
                {drafts.counts.oldest_pending_days !== null && (
                  <Text size="sm">
                    {t("queries.stats.drafts.oldest")}: {t("queries.index.age_days", { n: drafts.counts.oldest_pending_days })}
                  </Text>
                )}
              </Group>
              <Text size="xs" c="dimmed" mt={4}>
                {t("queries.stats.drafts.hint")}
              </Text>
              <Text size="sm" fw={600} mt="sm">
                {t("queries.stats.drafts.reject_reasons")}
              </Text>
              {drafts.reject_reasons.length === 0 ? (
                <Text size="sm" c="dimmed">
                  {t("queries.stats.drafts.none")}
                </Text>
              ) : (
                <Stack gap={2}>
                  {drafts.reject_reasons.map((r) => (
                    <Text key={r.id} size="sm">
                      <b>{r.label}</b> {r.reason}
                    </Text>
                  ))}
                </Stack>
              )}
            </Card>
          )}
        </Stack>
      </SimpleGrid>
    </>
  )
}
