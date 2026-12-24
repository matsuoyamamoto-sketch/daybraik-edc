// アクセスログ（DS-12 8.1、URS-AUD-007）。症例（試験の画面だけ）・ユーザー（失敗したログインの入力 ID を含む）・出来事・期間で絞り、新しい順（既定）か古い順に読む。
// 行を押すと右のパネルに条件・返したもの・要求 ID・ブラウザ等
import { router } from "@inertiajs/react"
import { Alert, Autocomplete, Button, Card, Drawer, Group, SegmentedControl, Select, Stack, Table, Text, TextInput } from "@mantine/core"
import { DateInput } from "@mantine/dates"
import { IconFilter } from "@tabler/icons-react"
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
import { useT } from "@/lib/i18n"
import type { AccessLogProps, AccessRow } from "@/types/audit"
import { SIDE_PANEL_STYLES } from "@/layout/shell"

const SUBJECTS_SHOWN = 3 // 一覧の行に出す症例の数（すべてはパネルに）

export default function AuditAccessLog({ scope, tabs, filters, options, error, page, export: exp }: AccessLogProps) {
  const t = useT()
  const url = activeUrl(tabs)
  const [form, setForm] = useState<Record<string, string | undefined>>(filters)
  const [selected, setSelected] = useState<AccessRow | null>(null)
  const { rows, more, hasMore, loading, failed } = useLoadMore(url, clean(filters), page)
  const set = (key: string) => (value: string | null) => setForm((f) => ({ ...f, [key]: value ?? undefined }))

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
              <TextInput
                label={t("audit.filters.subject")}
                value={form.subject ?? ""}
                onChange={(e) => set("subject")(e.currentTarget.value)}
                w={130}
                data-testid="access-filter-subject"
              />
            )}
            <Autocomplete
              label={t("audit.filters.user")}
              placeholder={t("audit.filters.user_placeholder")}
              data={options.users}
              value={form.user ?? ""}
              onChange={(v) => set("user")(v)}
              w={170}
              data-testid="access-filter-user"
            />
            <Select label={t("audit.filters.event")} data={options.events} value={form.event ?? null} onChange={set("event")} clearable w={200} data-testid="access-filter-event" />
            <DateInput label={t("audit.filters.from")} value={form.from ?? null} onChange={(v) => set("from")(v)} valueFormat="YYYY-MM-DD" clearable w={150} />
            <DateInput label={t("audit.filters.to")} value={form.to ?? null} onChange={(v) => set("to")(v)} valueFormat="YYYY-MM-DD" clearable w={150} />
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
              />
            </Stack>
            <Button type="submit" leftSection={<IconFilter size={16} />} variant="light" data-testid="access-search">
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
            {t("audit.access.empty")}
          </EmptyState>
        ) : (
          <Table.ScrollContainer minWidth={1000}>
            <Table highlightOnHover verticalSpacing="xs" data-testid="access-rows">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={170}>{t("audit.access.col_at")}</Table.Th>
                  <Table.Th w={150}>{t("audit.access.col_event")}</Table.Th>
                  <Table.Th w={150}>{t("audit.access.col_user")}</Table.Th>
                  <Table.Th w={90}>{t("audit.access.col_channel")}</Table.Th>
                  {scope === "study" && <Table.Th w={150}>{t("audit.access.col_subject")}</Table.Th>}
                  <Table.Th>{t("audit.access.col_tool")}</Table.Th>
                  <Table.Th w={130}>{t("audit.access.col_ip")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {rows.map((r) => (
                  <Table.Tr
                    key={r.id}
                    onClick={() => setSelected(r)}
                    style={{ cursor: "pointer" }}
                    className={selected?.id === r.id ? "edc-row-selected" : undefined}
                    data-testid={`access-row-${r.id}`}
                  >
                    <Table.Td className="edc-num">
                      <Text size="sm">{r.at}</Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm" c={r.event.endsWith("_failure") || r.event === "account_locked" ? "red" : undefined}>
                        {r.event_label}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">{r.actor ?? r.login_attempted ?? "-"}</Text>
                      {!r.actor && r.login_attempted && (
                        <Text size="xs" c="dimmed">
                          {t("audit.access.attempted")}
                        </Text>
                      )}
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">{r.channel_label}</Text>
                    </Table.Td>
                    {scope === "study" && (
                      <Table.Td>
                        <Text size="sm">
                          {r.subjects.slice(0, SUBJECTS_SHOWN).join(" ")}
                          {r.subjects.length > SUBJECTS_SHOWN && ` ${t("audit.access.more_subjects", { n: r.subjects.length - SUBJECTS_SHOWN })}`}
                        </Text>
                        {r.forms.length > 0 && (
                          <Text size="xs" c="dimmed" ff="monospace" lineClamp={1}>
                            {r.forms.join(" ")}
                          </Text>
                        )}
                      </Table.Td>
                    )}
                    <Table.Td>
                      {r.tool && (
                        <Text size="sm" ff={r.tool_label === r.tool ? "monospace" : undefined}>
                          {r.tool_label}
                        </Text>
                      )}
                      {r.filters && (
                        <Text size="xs" c="dimmed" ff="monospace" lineClamp={1} style={{ wordBreak: "break-all" }}>
                          {JSON.stringify(r.filters)}
                        </Text>
                      )}
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm" ff="monospace">
                        {r.client_ip ?? ""}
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
        title={t("audit.access.title")}
        styles={SIDE_PANEL_STYLES}
        shadow="xl"
        data-testid="access-detail"
      >
        {selected && (
          <InfoTable
            labelWidth={130}
            rows={[
              { label: t("audit.access.id"), value: selected.id },
              { label: t("audit.detail.at"), value: selected.at },
              { label: t("audit.detail.at_utc"), value: selected.at_utc },
              { label: t("audit.access.col_event"), value: `${selected.event_label}${t("common.paren", { text: selected.event })}` },
              { label: t("audit.access.col_user"), value: selected.actor ?? "-" },
              ...(selected.login_attempted ? [{ label: t("audit.access.attempted"), value: selected.login_attempted }] : []),
              { label: t("audit.access.col_channel"), value: selected.channel_label },
              ...(selected.tool ? [{ label: t("audit.access.col_tool"), value: <Text size="sm" ff="monospace">{selected.tool}</Text> }] : []),
              ...(selected.subjects.length > 0 ? [{ label: t("audit.filters.subject"), value: selected.subjects.join(" ") }] : []),
              ...(selected.forms.length > 0 ? [{ label: t("audit.filters.form"), value: <Text size="sm" ff="monospace">{selected.forms.join(" ")}</Text> }] : []),
              ...(selected.filters ? [{ label: t("audit.access.filters"), value: <JsonBlock text={JSON.stringify(selected.filters, null, 2)} /> }] : []),
              ...(selected.returned ? [{ label: t("audit.access.returned"), value: <JsonBlock text={JSON.stringify(selected.returned, null, 2)} /> }] : []),
              { label: t("audit.access.request_id"), value: <Text size="xs" ff="monospace">{selected.request_id}</Text> },
              { label: t("audit.access.col_ip"), value: selected.client_ip ?? "-" },
              { label: t("audit.access.user_agent"), value: <Text size="xs">{selected.user_agent ?? "-"}</Text> },
            ]}
          />
        )}
      </Drawer>
    </>
  )
}
