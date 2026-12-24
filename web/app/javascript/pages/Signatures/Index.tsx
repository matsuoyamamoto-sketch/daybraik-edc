// 署名の画面（DS-10 4 章。ユーザーの決定 2026-12-09: 署名待ち・要再署名の一覧、まとめての署名）。form.sign を持つ施設の症例
// （フォーム単位の試験は forms のフォーム）。署名できる行を選び、1 回の再認証でまとめて署名する（DS-10 決定 11。上限 100 件）
import { Link, router } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Checkbox, Group, Pagination, SegmentedControl, Select, Table, Text, TextInput } from "@mantine/core"
import { IconFilter, IconInfoCircle, IconSignature } from "@tabler/icons-react"
import { useState } from "react"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import SignDialog from "@/components/review/SignDialog"
import { useT } from "@/lib/i18n"
import type { Paged, SignatureRow } from "@/types/review"

type Props = {
  study: { id: number; oid: string }
  settings: { enabled: boolean; level: string; forms: string[]; target_type: "subject" | "form_instance" }
  filters: { status?: string; site?: string; q?: string }
  sites: { id: number; site_code: string }[]
  list: Paged<SignatureRow> | null
  meaning: string
  signer_name: string
  reauth: { first: boolean }
  max: number
  urls: { sign: string; index: string }
}

const STATE_COLORS: Record<SignatureRow["state"], string> = {
  ready: "teal",
  resign: "orange",
  in_progress: "gray",
  locked: "dark",
  signed: "indigo",
}

export default function SignaturesIndex({ settings, filters, sites, list, meaning, signer_name, reauth, max, urls }: Props) {
  const t = useT()
  const [form, setForm] = useState(filters)
  const [selected, setSelected] = useState<number[]>([])
  const [open, setOpen] = useState(false)
  const visit = (next: typeof form, page = 1) => {
    const data = Object.fromEntries(Object.entries({ ...next, page: page > 1 ? String(page) : undefined }).filter(([, v]) => v))
    setSelected([])
    router.get(urls.index, data, { preserveState: true, preserveScroll: page > 1 })
  }
  const rows = list?.rows ?? []
  const ready = rows.filter((r) => r.ready)
  const allSelected = ready.length > 0 && ready.every((r) => selected.includes(r.target_id))
  const toggle = (id: number) => setSelected((prev) => (prev.includes(id) ? prev.filter((x) => x !== id) : [...prev, id]))
  const targets = rows
    .filter((r) => selected.includes(r.target_id))
    .map((r) => ({ id: r.target_id, label: r.form_label ? `${r.subject_no}${t("common.dot_wide")}${r.form_label}` : r.subject_no }))
  const openQueries = rows.filter((r) => selected.includes(r.target_id)).reduce((n, r) => n + r.open_queries, 0)
  const pages = list ? Math.max(1, Math.ceil(list.total / list.per_page)) : 1

  return (
    <>
      <PageHeader
        title={t("signatures.index.title")}
        description={settings.level === "form" ? t("signatures.index.intro_form", { forms: settings.forms.join(", ") }) : t("signatures.index.intro_subject")}
      />
      {!settings.enabled || !list ? (
        <Alert color="gray" variant="light" icon={<IconInfoCircle size={18} />}>
          {t("signatures.index.disabled")}
        </Alert>
      ) : (
        <>
          <Card withBorder mb="md">
            <Group align="flex-end" gap="sm">
              <SegmentedControl
                value={form.status ?? "pending"}
                onChange={(v) => {
                  const next = { ...form, status: v === "pending" ? undefined : v }
                  setForm(next)
                  visit(next)
                }}
                data={["pending", "signed", "all"].map((v) => ({ value: v, label: t(`signatures.index.filter_${v}`) }))}
                data-testid="signatures-status"
              />
              <Select
                label={t("signatures.index.site")}
                data={sites.map((s) => ({ value: String(s.id), label: s.site_code }))}
                value={form.site ?? null}
                onChange={(v) => setForm((f) => ({ ...f, site: v ?? undefined }))}
                clearable
                w={140}
              />
              <TextInput label={t("signatures.index.subject_no")} value={form.q ?? ""} onChange={(e) => setForm((f) => ({ ...f, q: e.currentTarget.value || undefined }))} w={160} />
              <Button variant="default" leftSection={<IconFilter size={16} />} onClick={() => visit(form)}>
                {t("signatures.index.apply")}
              </Button>
            </Group>
          </Card>

          <Card withBorder padding={0}>
            <Group justify="space-between" p="sm">
              <Text size="sm" c="dimmed">
                {t("signatures.index.total", { n: list.total })}
              </Text>
              <Button
                color="indigo"
                leftSection={<IconSignature size={16} />}
                disabled={selected.length === 0 || selected.length > max}
                onClick={() => setOpen(true)}
                data-testid="signatures-sign-selected"
              >
                {t("signatures.index.sign_selected", { n: selected.length })}
              </Button>
            </Group>
            {selected.length > max && (
              <Text size="sm" c="red" px="sm" pb="sm">
                {t("signatures.index.too_many", { max })}
              </Text>
            )}
            {rows.length === 0 ? (
              <EmptyState>
                {t("signatures.index.empty")}
              </EmptyState>
            ) : (
              <Table highlightOnHover verticalSpacing="xs" data-testid="signatures-table">
                <Table.Thead>
                  <Table.Tr>
                    <Table.Th w={40}>
                      <Checkbox
                        checked={allSelected}
                        indeterminate={!allSelected && selected.length > 0}
                        disabled={ready.length === 0}
                        onChange={() => setSelected(allSelected ? [] : ready.map((r) => r.target_id))}
                        aria-label={t("signatures.index.select_all")}
                        data-testid="signatures-select-all"
                      />
                    </Table.Th>
                    <Table.Th>{t("signatures.index.col_subject")}</Table.Th>
                    <Table.Th>{t("signatures.index.col_site")}</Table.Th>
                    {settings.level === "form" && <Table.Th>{t("signatures.index.col_form")}</Table.Th>}
                    <Table.Th>{t("signatures.index.col_state")}</Table.Th>
                    <Table.Th>{t("signatures.index.col_forms")}</Table.Th>
                    <Table.Th>{t("signatures.index.col_queries")}</Table.Th>
                    <Table.Th>{t("signatures.index.col_signed_at")}</Table.Th>
                  </Table.Tr>
                </Table.Thead>
                <Table.Tbody>
                  {rows.map((r) => (
                    <Table.Tr key={r.target_id} data-testid={`signature-row-${r.subject_no}`}>
                      <Table.Td>
                        {r.ready && (
                          <Checkbox
                            checked={selected.includes(r.target_id)}
                            onChange={() => toggle(r.target_id)}
                            aria-label={r.subject_no}
                            data-testid={`signature-select-${r.subject_no}`}
                          />
                        )}
                      </Table.Td>
                      <Table.Td className="edc-num">
                        <Anchor component={Link} href={r.href} fw={600}>
                          {r.subject_no}
                        </Anchor>
                        {r.is_test && (
                          <Badge variant="light" color="gray" size="xs" ml={6}>
                            {t("common.test")}
                          </Badge>
                        )}
                      </Table.Td>
                      <Table.Td>{r.site_code}</Table.Td>
                      {settings.level === "form" && <Table.Td>{r.form_label}</Table.Td>}
                      <Table.Td>
                        <Badge variant="light" color={STATE_COLORS[r.state]}>
                          {t(`signatures.index.states.${r.state}`)}
                        </Badge>
                      </Table.Td>
                      <Table.Td className="edc-num">
                        {r.incomplete > 0 ? t("signatures.index.incomplete", { n: r.incomplete, total: r.forms }) : r.forms}
                      </Table.Td>
                      <Table.Td className="edc-num">{r.open_queries > 0 ? <Text c="orange.8">{r.open_queries}</Text> : 0}</Table.Td>
                      <Table.Td className="edc-num">{r.signed_at}</Table.Td>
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
          <SignDialog
            opened={open}
            onClose={() => setOpen(false)}
            url={urls.sign}
            targetType={settings.target_type}
            targets={targets}
            meaning={meaning}
            signerName={signer_name}
            firstReauth={reauth.first}
            onSigned={() => setSelected([])}
            notes={
              openQueries > 0 ? (
                <Alert color="orange" variant="light" py={6}>
                  {t("signatures.card.open_queries", { n: openQueries })}
                </Alert>
              ) : undefined
            }
          />
        </>
      )}
    </>
  )
}
