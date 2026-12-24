// 監査証跡（DS-12 8.1・8.2、URS-AUD-005〜007）。症例・フォーム・項目・ユーザー・期間で絞り、新しい順（既定）か古い順に読む。
// 続きは「さらに 100 件を読む」。行を押すと右のパネルに変更の前後・理由・文脈。identifiable の値は施設の data.view がなければ伏せる
import { router } from "@inertiajs/react"
import { Alert, Anchor, Autocomplete, Badge, Button, Card, Drawer, Group, SegmentedControl, Select, Stack, Table, Text, TextInput } from "@mantine/core"
import { DateInput } from "@mantine/dates"
import { IconFilter, IconLock } from "@tabler/icons-react"
import { useState } from "react"
import EmptyState from "@/components/EmptyState"
import InfoTable from "@/components/InfoTable"
import AuditExportButton from "@/components/audit/AuditExportButton"
import AuditHeader from "@/components/audit/AuditHeader"
import { activeUrl } from "@/components/audit/AuditTabs"
import { clean } from "@/components/audit/filters"
import JsonBlock from "@/components/audit/JsonBlock"
import MoreButton from "@/components/audit/MoreButton"
import useLoadMore from "@/components/audit/useLoadMore"
import { isItemValue, valueText } from "@/components/audit/values"
import { reasonLabel } from "@/lib/auditReason"
import { useT } from "@/lib/i18n"
import type { AuditRow, AuditTrailProps } from "@/types/audit"
import { SIDE_PANEL_STYLES } from "@/layout/shell"

export default function AuditTrail({ scope, tabs, filters, options, error, page, export: exp }: AuditTrailProps) {
  const t = useT()
  const url = activeUrl(tabs)
  const [form, setForm] = useState<Record<string, string | undefined>>(filters)
  const [selected, setSelected] = useState<AuditRow | null>(null)
  const { rows, more, hasMore, loading, failed } = useLoadMore(url, clean(filters), page)
  const set = (key: string) => (value: string | null) =>
    setForm((f) => ({ ...f, [key]: value ?? undefined, ...(key === "form" ? { item: undefined } : {}) }))
  const plansUrl = tabs.items.find((x) => x.key === "plans")?.url

  return (
    <>
      <AuditHeader scope={scope} tabs={tabs} actions={exp && <AuditExportButton exp={exp} filters={clean(filters)} />} />
      <Card withBorder mb="md">
        <form
          onSubmit={(e) => {
            e.preventDefault()
            router.get(url, clean(form), { preserveState: true })
          }}
        >
          <Group align="flex-end" gap="sm">
            {scope === "study" && (
              <>
                <TextInput label={t("audit.filters.subject")} value={form.subject ?? ""} onChange={(e) => set("subject")(e.currentTarget.value)} w={130} data-testid="audit-filter-subject" />
                <Select label={t("audit.filters.form")} data={options.forms} value={form.form ?? null} onChange={set("form")} clearable searchable w={220} data-testid="audit-filter-form" />
                <Select
                  label={t("audit.filters.item")}
                  data={form.form ? (options.items[form.form] ?? []) : []}
                  value={form.item ?? null}
                  onChange={set("item")}
                  disabled={!form.form}
                  clearable
                  searchable
                  w={220}
                  data-testid="audit-filter-item"
                />
              </>
            )}
            <Autocomplete
              label={t("audit.filters.user")}
              placeholder={t("audit.filters.user_placeholder")}
              data={options.users}
              value={form.user ?? ""}
              onChange={(v) => set("user")(v)}
              w={170}
              data-testid="audit-filter-user"
            />
            <DateInput label={t("audit.filters.from")} value={form.from ?? null} onChange={(v) => set("from")(v)} valueFormat="YYYY-MM-DD" clearable w={150} data-testid="audit-filter-from" />
            <DateInput label={t("audit.filters.to")} value={form.to ?? null} onChange={(v) => set("to")(v)} valueFormat="YYYY-MM-DD" clearable w={150} data-testid="audit-filter-to" />
            <Stack gap={4}>
              <Text size="sm" fw={500}>
                {t("audit.filters.order")}
              </Text>
              <SegmentedControl
                value={form.order ?? "desc"}
                onChange={(v) => set("order")(v)}
                data={[
                  { value: "desc", label: t("audit.filters.desc") },
                  { value: "asc", label: t("audit.filters.asc") },
                ]}
                data-testid="audit-order"
              />
            </Stack>
            <Button type="submit" leftSection={<IconFilter size={16} />} variant="light" data-testid="audit-search">
              {t("audit.filters.search")}
            </Button>
            <Button variant="subtle" color="gray" onClick={() => router.get(url)}>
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
        {rows.length === 0 ? (
          <EmptyState>
            {t("audit.trail.empty")}
          </EmptyState>
        ) : (
          <Table.ScrollContainer minWidth={1000}>
            <Table highlightOnHover verticalSpacing="xs" data-testid="audit-rows">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={170}>{t("audit.trail.col_at")}</Table.Th>
                  <Table.Th w={150}>{t("audit.trail.col_actor")}</Table.Th>
                  <Table.Th w={220}>{t("audit.trail.col_action")}</Table.Th>
                  <Table.Th w={240}>{t("audit.trail.col_target")}</Table.Th>
                  <Table.Th>{t("audit.trail.col_change")}</Table.Th>
                  <Table.Th w={180}>{t("audit.trail.col_reason")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {rows.map((r) => (
                  <Table.Tr
                    key={r.seq}
                    onClick={() => setSelected(r)}
                    style={{ cursor: "pointer" }}
                    className={selected?.seq === r.seq ? "edc-row-selected" : undefined}
                    data-testid={`audit-row-${r.seq}`}
                  >
                    <Table.Td className="edc-num">
                      <Text size="sm">{r.at}</Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">{r.actor}</Text>
                      <Text size="xs" c="dimmed">
                        {r.channel_label}
                        {t("common.dot")}
                        {r.origin_label}
                      </Text>
                      {r.test_role && (
                        <Badge size="xs" color="grape" variant="light" data-testid={`audit-test-role-${r.seq}`}>
                          {t("audit.trail.test_role", { role: r.test_role })}
                        </Badge>
                      )}
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">{r.action_label ?? r.action}</Text>
                      {r.action_label && (
                        <Text size="xs" c="dimmed" ff="monospace">
                          {r.action}
                        </Text>
                      )}
                    </Table.Td>
                    <Table.Td>
                      <Target row={r} />
                    </Table.Td>
                    <Table.Td>
                      <Change row={r} />
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm" lineClamp={2}>
                        {reasonLabel(r.action, r.reason, t) ?? ""}
                      </Text>
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
        )}
        <MoreButton shown={rows.length} hasMore={hasMore} loading={loading} failed={failed} onMore={more} />
      </Card>
      <Drawer
        opened={selected !== null}
        onClose={() => setSelected(null)}
        position="right"
        size={520}
        withOverlay={false}
        lockScroll={false}
        trapFocus={false}
        closeOnClickOutside={false}
        title={t("audit.detail.title")}
        styles={SIDE_PANEL_STYLES}
        shadow="xl"
        data-testid="audit-detail"
      >
        {selected && <Detail row={selected} plansUrl={scope === "study" ? plansUrl : undefined} />}
      </Drawer>
    </>
  )
}

function Target({ row }: { row: AuditRow }) {
  const t = useT()
  if (row.subject_no || row.form_oid) {
    return (
      <>
        <Text size="sm">
          {[row.subject_no, row.event ?? row.event_oid, row.form ?? row.form_oid].filter(Boolean).join(t("common.dot"))}
        </Text>
        {row.item_oid && (
          <Text size="xs" c="dimmed">
            {row.item ?? row.item_oid}
            {row.row_no && row.row_no > 1 ? `${t("common.dot")}${t("audit.trail.row", { n: row.row_no })}` : ""}
          </Text>
        )}
      </>
    )
  }
  return (
    <Text size="sm" lineClamp={2}>
      {row.target_ref ?? row.target_type ?? ""}
    </Text>
  )
}

function Change({ row }: { row: AuditRow }) {
  const t = useT()
  if (row.masked) {
    return (
      <Badge color="gray" variant="light" leftSection={<IconLock size={12} />} data-testid="audit-masked">
        {t("audit.trail.masked")}
      </Badge>
    )
  }
  if (isItemValue(row.new_value) || isItemValue(row.old_value)) {
    return (
      <Text size="sm" className="edc-num">
        {row.old_value !== null && row.old_value !== undefined && (
          <Text span td="line-through" c="dimmed" mr={6}>
            {valueText(row.old_value, t)}
          </Text>
        )}
        {valueText(row.new_value, t)}
      </Text>
    )
  }
  if (row.new_value === null || row.new_value === undefined) return null
  return (
    <Text size="xs" c="dimmed" ff="monospace" lineClamp={2} style={{ wordBreak: "break-all" }}>
      {valueText(row.new_value, t)}
    </Text>
  )
}

function Detail({ row, plansUrl }: { row: AuditRow; plansUrl?: string }) {
  const t = useT()
  const value = (v: unknown, testId: string) =>
    row.masked ? (
      <Text size="sm" c="dimmed">
        {t("audit.trail.masked")}
      </Text>
    ) : v === null || v === undefined ? (
      "-"
    ) : isItemValue(v) || typeof v !== "object" ? (
      <Text size="sm" data-testid={testId}>
        {valueText(v, t)}
      </Text>
    ) : (
      <JsonBlock text={valueText(v, t, true)} testId={testId} />
    )
  return (
    <Stack gap="sm">
      {row.masked && (
        <Alert color="gray" variant="light" icon={<IconLock size={16} />}>
          {t("audit.trail.masked_help")}
        </Alert>
      )}
      <InfoTable
        labelWidth={130}
        rows={[
          { label: t("audit.detail.seq"), value: row.seq },
          { label: t("audit.detail.at"), value: row.at },
          { label: t("audit.detail.at_utc"), value: row.at_utc },
          { label: t("audit.detail.actor"), value: row.actor_name ? `${row.actor}${t("common.paren", { text: row.actor_name })}` : row.actor },
          { label: t("audit.detail.channel"), value: `${row.channel_label}${t("common.dot")}${row.origin_label}` },
          ...(row.test_role ? [{ label: t("audit.detail.test_role"), value: t("audit.trail.test_role", { role: row.test_role }) }] : []),
          { label: t("audit.detail.action"), value: row.action_description ? `${row.action_description}${t("common.paren", { text: row.action })}` : row.action },
          { label: t("audit.detail.target"), value: [row.target_type, row.target_ref].filter(Boolean).join(t("common.dot")) || "-" },
          ...(row.subject_no ? [{ label: t("audit.detail.subject"), value: row.subject_no }] : []),
          ...(row.event_oid ? [{ label: t("audit.detail.event"), value: row.event ? `${row.event}${t("common.paren", { text: row.event_oid })}` : row.event_oid }] : []),
          ...(row.form_oid ? [{ label: t("audit.detail.form"), value: row.form ? `${row.form}${t("common.paren", { text: row.form_oid })}` : row.form_oid }] : []),
          ...(row.item_oid
            ? [
                {
                  label: t("audit.detail.item"),
                  value: `${row.item ? `${row.item}${t("common.paren", { text: row.item_oid })}` : row.item_oid}${row.row_no ? `${t("common.dot")}${t("audit.trail.row", { n: row.row_no })}` : ""}`,
                },
              ]
            : []),
          { label: t("audit.detail.old_value"), value: value(row.old_value, "audit-old-value") },
          { label: t("audit.detail.new_value"), value: value(row.new_value, "audit-new-value") },
          { label: t("audit.detail.reason"), value: reasonLabel(row.action, row.reason, t) ?? "-" },
          { label: t("audit.detail.request_id"), value: <Text size="xs" ff="monospace">{row.request_id}</Text> },
          ...(row.mcp_plan_id
            ? [
                {
                  label: t("audit.detail.plan"),
                  value: plansUrl ? (
                    <Anchor href={`${plansUrl}?${new URLSearchParams({ number: row.mcp_plan_id, state: "all" }).toString()}`} size="xs" ff="monospace">
                      {row.mcp_plan_id}
                    </Anchor>
                  ) : (
                    <Text size="xs" ff="monospace">{row.mcp_plan_id}</Text>
                  ),
                },
              ]
            : []),
        ]}
      />
    </Stack>
  )
}
