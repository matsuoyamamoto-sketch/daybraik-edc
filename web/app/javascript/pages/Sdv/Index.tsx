// SDV の一覧（DS-10 5 章。ユーザーの決定 2026-12-09）。sdv.record を持つ施設の、SDV の対象のあるフォーム。
// 既定は未了・一部・SDV 後に修正。修正された項目は SDV した値 → 今の値を示す。記録はフォームの画面で行う
import { Link, router } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Group, Pagination, SegmentedControl, Select, Stack, Table, Text, TextInput } from "@mantine/core"
import { IconArrowRight, IconFilter, IconInfoCircle } from "@tabler/icons-react"
import { useState } from "react"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"
import type { Paged, SdvRow } from "@/types/review"

type Props = {
  study: { id: number; oid: string }
  settings: { enabled: boolean; full_first_subjects: number }
  filters: { status?: string; site?: string; q?: string }
  sites: { id: number; site_code: string }[]
  list: Paged<SdvRow> | null
  urls: { index: string }
}

const STATUS_COLORS: Record<string, string> = { pending: "gray", partial: "yellow", modified: "orange", done: "teal", not_required: "gray" }

export default function SdvIndex({ settings, filters, sites, list, urls }: Props) {
  const t = useT()
  const [form, setForm] = useState(filters)
  const visit = (next: typeof form, page = 1) => {
    const data = Object.fromEntries(Object.entries({ ...next, page: page > 1 ? String(page) : undefined }).filter(([, v]) => v))
    router.get(urls.index, data, { preserveState: true, preserveScroll: page > 1 })
  }
  const pages = list ? Math.max(1, Math.ceil(list.total / list.per_page)) : 1

  return (
    <>
      <PageHeader title={t("sdv.index.title")} description={t("sdv.index.intro")} />
      {!settings.enabled || !list ? (
        <Alert color="gray" variant="light" icon={<IconInfoCircle size={18} />}>
          {t("sdv.index.disabled")}
        </Alert>
      ) : (
        <>
          <Card withBorder mb="md">
            <Group align="flex-end" gap="sm">
              <SegmentedControl
                value={form.status ?? "todo"}
                onChange={(v) => {
                  const next = { ...form, status: v === "todo" ? undefined : v }
                  setForm(next)
                  visit(next)
                }}
                data={["todo", "modified", "done", "all"].map((v) => ({ value: v, label: t(`sdv.index.filter_${v}`) }))}
                data-testid="sdv-status"
              />
              <Select
                label={t("sdv.index.site")}
                data={sites.map((s) => ({ value: String(s.id), label: s.site_code }))}
                value={form.site ?? null}
                onChange={(v) => setForm((f) => ({ ...f, site: v ?? undefined }))}
                clearable
                w={140}
              />
              <TextInput label={t("sdv.index.subject_no")} value={form.q ?? ""} onChange={(e) => setForm((f) => ({ ...f, q: e.currentTarget.value || undefined }))} w={160} />
              <Button variant="default" leftSection={<IconFilter size={16} />} onClick={() => visit(form)}>
                {t("sdv.index.apply")}
              </Button>
            </Group>
          </Card>
          <Card withBorder padding={0}>
            <Text size="sm" c="dimmed" p="sm">
              {t("sdv.index.total", { n: list.total })}
            </Text>
            {list.rows.length === 0 ? (
              <EmptyState>
                {t("sdv.index.empty")}
              </EmptyState>
            ) : (
              <Table highlightOnHover verticalSpacing="xs" className="edc-badge-full" data-testid="sdv-table">
                <Table.Thead>
                  <Table.Tr>
                    <Table.Th>{t("sdv.index.col_subject")}</Table.Th>
                    <Table.Th>{t("sdv.index.col_site")}</Table.Th>
                    <Table.Th>{t("sdv.index.col_form")}</Table.Th>
                    <Table.Th>{t("sdv.index.col_status")}</Table.Th>
                    <Table.Th>{t("sdv.index.col_progress")}</Table.Th>
                    <Table.Th>{t("sdv.index.col_modified")}</Table.Th>
                    <Table.Th>{t("sdv.index.col_last")}</Table.Th>
                  </Table.Tr>
                </Table.Thead>
                <Table.Tbody>
                  {list.rows.map((r) => (
                    <Table.Tr key={r.form_instance_id} data-testid={`sdv-row-${r.subject_no}`}>
                      <Table.Td className="edc-num">
                        {r.subject_no}
                        {r.is_test && (
                          <Badge variant="light" color="gray" size="xs" ml={6}>
                            {t("common.test")}
                          </Badge>
                        )}
                      </Table.Td>
                      <Table.Td>{r.site_code}</Table.Td>
                      <Table.Td>
                        <Anchor component={Link} href={r.href} size="sm">
                          {r.form_label}
                        </Anchor>
                        {r.lock_level && (
                          <Badge variant="light" color={r.lock_level === "lock" ? "dark" : "blue"} size="xs" ml={6}>
                            {t(`locks.levels.${r.lock_level}`)}
                          </Badge>
                        )}
                      </Table.Td>
                      <Table.Td>
                        <Badge variant="light" color={STATUS_COLORS[r.sdv_status] ?? "gray"}>
                          {t(`sdv.statuses.${r.sdv_status}`)}
                        </Badge>
                      </Table.Td>
                      <Table.Td className="edc-num">
                        {r.done} / {r.required}
                      </Table.Td>
                      <Table.Td>
                        <Stack gap={2}>
                          {r.modified.map((m, i) => (
                            <Text key={i} size="xs" data-testid="sdv-modified-item">
                              <Text span fw={600} size="xs">
                                {m.label}
                              </Text>
                              {": "}
                              <Text span c="dimmed" size="xs">
                                {m.previous ?? "—"}
                              </Text>
                              <IconArrowRight size={10} style={{ margin: "0 4px" }} />
                              {m.current || "—"}
                            </Text>
                          ))}
                        </Stack>
                      </Table.Td>
                      <Table.Td className="edc-num">{r.last_verified_at}</Table.Td>
                    </Table.Tr>
                  ))}
                </Table.Tbody>
              </Table>
            )}
            {pages > 1 && (
              <Group justify="center" p="sm">
                <Pagination total={pages} value={list.page} onChange={(p) => visit(form, p)} />
              </Group>
            )}
          </Card>
        </>
      )}
    </>
  )
}
