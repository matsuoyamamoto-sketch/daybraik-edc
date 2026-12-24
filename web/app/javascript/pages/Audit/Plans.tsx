// MCP の plan の一覧（DS-12 8.4、DS-08 残る確認事項 No.3）。既定は「適用済み・有効期限内」の過去 30 日。
// 状態・ツール・作成者・期間・番号で絞る。行を押すと右のパネルに検証の結果と計算した変更（JSON で読む）
import { router } from "@inertiajs/react"
import { Alert, Autocomplete, Badge, Button, Card, Drawer, Group, List, Loader, Pagination, Select, Stack, Table, Text, TextInput, Title } from "@mantine/core"
import { DateInput } from "@mantine/dates"
import { IconFilter } from "@tabler/icons-react"
import { useEffect, useState } from "react"
import EmptyState from "@/components/EmptyState"
import InfoTable from "@/components/InfoTable"
import AuditHeader from "@/components/audit/AuditHeader"
import { clean } from "@/components/audit/filters"
import JsonBlock from "@/components/audit/JsonBlock"
import { useT } from "@/lib/i18n"
import type { PlanDetail, PlanMessage, PlanRow, PlansProps } from "@/types/audit"
import { SIDE_PANEL_STYLES } from "@/layout/shell"

const STATE_COLORS: Record<PlanRow["state"], string> = { applied: "teal", pending: "blue", expired: "gray", not_applicable: "red" }

export default function AuditPlans({ scope, tabs, filters, error, options, rows, list, urls }: PlansProps) {
  const t = useT()
  const [form, setForm] = useState<Record<string, string | undefined>>(filters)
  const [selected, setSelected] = useState<PlanRow | null>(null)
  const set = (key: string) => (value: string | null) => setForm((f) => ({ ...f, [key]: value ?? undefined }))
  const pages = Math.max(1, Math.ceil(list.total / list.per_page))
  // 期間の「から」を消して検索したときは、既定（過去 30 日）に戻さず期間なしにする（from を空で送る）
  const visit = (next: Record<string, string | undefined>, page = 1) =>
    router.get(urls.index, { ...clean(next), ...(next.from ? {} : { from: "" }), ...(page > 1 ? { page: String(page) } : {}) }, { preserveState: true })

  return (
    <>
      <AuditHeader scope={scope} tabs={tabs} />
      <Text size="sm" c="dimmed" mb="md">
        {t("audit.plans.intro")}
      </Text>
      <Card withBorder mb="md">
        <form
          onSubmit={(e) => {
            e.preventDefault()
            visit(form)
          }}
        >
          <Group align="flex-end" gap="sm">
            <Select label={t("audit.filters.state")} data={options.states} value={form.state ?? "active"} onChange={set("state")} allowDeselect={false} w={210} data-testid="plan-filter-state" />
            <Select label={t("audit.filters.tool")} data={options.tools} value={form.tool ?? null} onChange={set("tool")} clearable w={190} />
            <Autocomplete label={t("audit.filters.creator")} data={options.users} value={form.creator ?? ""} onChange={(v) => set("creator")(v)} w={160} />
            <DateInput label={t("audit.filters.from")} value={form.from ?? null} onChange={(v) => set("from")(v)} valueFormat="YYYY-MM-DD" clearable w={150} data-testid="plan-filter-from" />
            <DateInput label={t("audit.filters.to")} value={form.to ?? null} onChange={(v) => set("to")(v)} valueFormat="YYYY-MM-DD" clearable w={150} />
            <TextInput label={t("audit.filters.number")} value={form.number ?? ""} onChange={(e) => set("number")(e.currentTarget.value)} w={260} ff="monospace" />
            <Button type="submit" leftSection={<IconFilter size={16} />} variant="light" data-testid="plan-search">
              {t("audit.filters.search")}
            </Button>
            <Button variant="subtle" color="gray" onClick={() => router.get(urls.index)}>
              {t("audit.filters.clear")}
            </Button>
          </Group>
        </form>
      </Card>
      {error && (
        <Alert color="red" variant="light" mb="md">
          {error}
        </Alert>
      )}
      <Card withBorder padding={0}>
        <Text size="sm" c="dimmed" px="md" py="xs">
          {t("audit.plans.total", { n: list.total })}
        </Text>
        {rows.length === 0 ? (
          <EmptyState>
            {t("audit.plans.empty")}
          </EmptyState>
        ) : (
          <Table.ScrollContainer minWidth={900}>
            <Table highlightOnHover verticalSpacing="xs" data-testid="plan-rows">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={170}>{t("audit.plans.col_created")}</Table.Th>
                  <Table.Th w={290}>{t("audit.plans.col_number")}</Table.Th>
                  <Table.Th w={170}>{t("audit.plans.col_tool")}</Table.Th>
                  <Table.Th w={130}>{t("audit.plans.col_creator")}</Table.Th>
                  <Table.Th>{t("audit.plans.col_state")}</Table.Th>
                  <Table.Th w={170}>{t("audit.plans.col_applied")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {rows.map((r) => (
                  <Table.Tr
                    key={r.id}
                    onClick={() => setSelected(r)}
                    style={{ cursor: "pointer" }}
                    className={selected?.id === r.id ? "edc-row-selected" : undefined}
                    data-testid={`plan-row-${r.id}`}
                  >
                    <Table.Td className="edc-num">{r.created_at}</Table.Td>
                    <Table.Td>
                      <Text size="xs" ff="monospace">
                        {r.number}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm" ff="monospace">
                        {r.tool}
                      </Text>
                      <Text size="xs" c="dimmed">
                        {r.effect_label}
                      </Text>
                    </Table.Td>
                    <Table.Td>{r.creator ?? "-"}</Table.Td>
                    <Table.Td>
                      <Group gap={6}>
                        <Badge color={STATE_COLORS[r.state]} variant="light">
                          {r.state_label}
                        </Badge>
                        {!!r.error_count && (
                          <Badge color="red" variant="outline" size="sm">
                            {t("audit.plans.detail.errors")} {r.error_count}
                          </Badge>
                        )}
                        {!!r.warning_count && (
                          <Badge color="yellow" variant="outline" size="sm">
                            {t("audit.plans.detail.warnings")} {r.warning_count}
                          </Badge>
                        )}
                      </Group>
                    </Table.Td>
                    <Table.Td className="edc-num">{r.applied_at || "-"}</Table.Td>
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
      <Drawer
        opened={selected !== null}
        onClose={() => setSelected(null)}
        position="right"
        size={560}
        withOverlay={false}
        lockScroll={false}
        trapFocus={false}
        closeOnClickOutside={false}
        title={t("audit.plans.detail.title")}
        styles={SIDE_PANEL_STYLES}
        shadow="xl"
        data-testid="plan-detail"
      >
        {selected && <PlanPanel url={urls.plan.replace(":id", String(selected.id))} />}
      </Drawer>
    </>
  )
}

function PlanPanel({ url }: { url: string }) {
  const t = useT()
  const [plan, setPlan] = useState<PlanDetail | null>(null)
  const [failed, setFailed] = useState(false)
  useEffect(() => {
    const controller = new AbortController()
    setPlan(null)
    setFailed(false)
    fetch(url, { headers: { Accept: "application/json" }, credentials: "same-origin", signal: controller.signal })
      .then((r) => (r.ok ? r.json() : Promise.reject(new Error(String(r.status)))))
      .then((body: { plan: PlanDetail }) => setPlan(body.plan))
      .catch((e: unknown) => {
        if (!(e instanceof DOMException && e.name === "AbortError")) setFailed(true)
      })
    return () => controller.abort()
  }, [url])

  if (failed) return <Alert color="red" variant="light">{t("audit.plans.detail.load_failed")}</Alert>
  if (!plan) return <Loader size="sm" />
  const messages = (list: PlanMessage[]) =>
    list.length === 0 ? (
      <Text size="sm" c="dimmed">
        {t("audit.plans.detail.none")}
      </Text>
    ) : (
      <List size="sm" spacing={2}>
        {list.map((m, i) => (
          <List.Item key={i}>
            {m.path && (
              <Text span size="xs" ff="monospace" c="dimmed" mr={6}>
                {m.path}
              </Text>
            )}
            {m.message ?? m.code ?? JSON.stringify(m)}
          </List.Item>
        ))}
      </List>
    )
  return (
    <Stack gap="sm" data-testid="plan-panel">
      <InfoTable
        labelWidth={150}
        rows={[
          { label: t("audit.plans.col_number"), value: <Text size="xs" ff="monospace">{plan.number}</Text> },
          { label: t("audit.plans.col_tool"), value: plan.tool },
          { label: t("audit.plans.detail.effect"), value: plan.effect_label },
          { label: t("audit.plans.detail.env"), value: plan.env },
          { label: t("audit.plans.col_creator"), value: plan.creator ?? "-" },
          { label: t("audit.plans.col_created"), value: plan.created_at },
          { label: t("audit.plans.detail.expires"), value: plan.expires_at },
          { label: t("audit.plans.col_state"), value: plan.state_label },
          { label: t("audit.plans.col_applied"), value: plan.applied_at || "-" },
          { label: t("audit.plans.detail.client"), value: plan.client ?? "-" },
          { label: t("audit.plans.detail.digest"), value: <Text size="xs" ff="monospace" style={{ wordBreak: "break-all" }}>{plan.digest}</Text> },
          { label: t("audit.plans.detail.request_id"), value: <Text size="xs" ff="monospace">{plan.request_id}</Text> },
          { label: t("audit.plans.detail.applied_request_id"), value: <Text size="xs" ff="monospace">{plan.applied_request_id ?? "-"}</Text> },
        ]}
      />
      <Title order={4} size="h5">{t("audit.plans.detail.errors")}</Title>
      {messages(plan.errors)}
      <Title order={4} size="h5">{t("audit.plans.detail.warnings")}</Title>
      {messages(plan.warnings)}
      <Title order={4} size="h5">{t("audit.plans.detail.changes")}</Title>
      {plan.truncated && (
        <Text size="xs" c="dimmed">
          {t("audit.plans.detail.truncated", { n: plan.truncated })}
        </Text>
      )}
      <JsonBlock text={plan.changes} testId="plan-changes" />
    </Stack>
  )
}
