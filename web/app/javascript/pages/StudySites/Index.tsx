// 試験の施設の一覧（DS-04 8 章。study.read。施設を限った付与ではその施設の行だけ）と CSV・Excel の書き出し。
// site.manage には入力の形（確認の印と状態。2026-12-16）: 変えた行を一括取り込みと同じ確かめの画面に送る（まだ保存しない）。
// 入力は Inertia の履歴に覚え、確かめの画面から戻ると残る。変えた行があるまま画面を離れるときは確かめの窓で止める
import { Link, router, useRemember } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Checkbox, Group, NativeSelect, Stack, Table, Text } from "@mantine/core"
import { IconDownload, IconFileImport, IconPencil, IconPlus } from "@tabler/icons-react"
import type { ReactNode } from "react"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import { useUnsavedChangesGuard } from "@/hooks/useUnsavedChangesGuard"
import { useT } from "@/lib/i18n"

export const SITE_STATUS_COLORS: Record<string, string> = {
  pending: "gray",
  enrolling: "teal",
  enrollment_closed: "orange",
  closed: "dark",
  cancelled: "red",
}
// 登録開始の条件の確認の印（DS-04 3.2・4.2。2026-12-16 に日付から印に変えた）
export const SITE_CHECKS = ["irb_approved", "head_approved", "contract_signed"] as const
export type SiteCheck = (typeof SITE_CHECKS)[number]
export type SiteChecks = Record<SiteCheck, boolean>

type SiteRow = {
  id: number
  site_code: string
  url: string
  name: string
  institution_code: string
  status: string
  status_code: string
  pi: string
  subjects: number
  open_queries: number
  // 入力の形の欄（site.manage だけ）。checks が false なら確認の印は変えられない（終了・中止）。statuses は今の状態と移れる状態
  edit: { checks: boolean; statuses: { value: string; label: string }[] } | null
} & SiteChecks
type Props = {
  study: { id: number; oid: string }
  sites: SiteRow[]
  limited: boolean
  pending_requests: string | null
  urls: {
    new: string | null
    import: string | null
    list_edit: string | null
    requests: string | null
    csv: string
    xlsx: string
  }
}
type Change = Partial<SiteChecks & { status: string }>

export default function StudySitesIndex({ study, sites, limited, pending_requests, urls }: Props) {
  const t = useT()
  // 入力の形（null は見るだけ）。値は元と違う欄だけを持つ
  const [changes, setChanges] = useRemember<Record<number, Change> | null>(null, "StudySites/Index:list_edit")
  const editing = changes !== null && urls.list_edit !== null
  const changed = editing ? sites.filter((s) => Object.keys(changes[s.id] ?? {}).length > 0) : []
  useUnsavedChangesGuard(changed.length > 0, t)

  const original = (s: SiteRow, key: keyof Change) => (key === "status" ? s.status_code : s[key])
  const isChanged = (s: SiteRow, key: keyof Change) => changes?.[s.id]?.[key] !== undefined
  const setValue = (s: SiteRow, key: keyof Change, value: boolean | string) =>
    setChanges((prev) => {
      const row: Change = { ...prev?.[s.id] }
      if (value === original(s, key)) delete row[key]
      else Object.assign(row, { [key]: value })
      return { ...prev, [s.id]: row }
    })
  const review = () => {
    if (urls.list_edit) router.post(urls.list_edit, { rows: changed.map((s) => ({ id: s.id, ...changes?.[s.id] })) })
  }
  // 変えた欄は色を付ける
  const cell = (s: SiteRow, key: keyof Change, input: ReactNode) => (
    <Table.Td
      key={key}
      data-changed={isChanged(s, key) || undefined}
      bg={isChanged(s, key) ? "var(--mantine-color-yellow-light)" : undefined}
    >
      {input}
    </Table.Td>
  )

  return (
    <Stack gap="md">
      <PageHeader
        title={t("sites.index.title", { oid: study.oid })}
        actions={
          editing ? (
            <>
              <Button onClick={review} disabled={changed.length === 0}>
                {t("sites.list_edit.check", { count: changed.length })}
              </Button>
              <Button variant="default" onClick={() => setChanges(null)}>
                {t("sites.list_edit.discard")}
              </Button>
            </>
          ) : (
            <>
              {urls.list_edit && sites.length > 0 && (
                <Button variant="default" onClick={() => setChanges({})} leftSection={<IconPencil size={16} />}>
                  {t("sites.list_edit.start")}
                </Button>
              )}
              {urls.new && (
                <Button component={Link} href={urls.new} leftSection={<IconPlus size={16} />}>
                  {t("sites.add.title_short")}
                </Button>
              )}
              {urls.import && (
                <Button component={Link} href={urls.import} variant="default" leftSection={<IconFileImport size={16} />}>
                  {t("sites.import.title_short")}
                </Button>
              )}
            </>
          )
        }
      />
      {editing && (
        <Text size="sm" c="dimmed">
          {t("sites.list_edit.intro")}
        </Text>
      )}
      {limited && (
        <Text size="sm" c="dimmed">
          {t("sites.index.limited")}
        </Text>
      )}
      {pending_requests && urls.requests && (
        <Alert color="orange" variant="light">
          <Anchor component={Link} href={urls.requests}>
            {pending_requests}
          </Anchor>
        </Alert>
      )}
      {/* 書き出しはファイル（Inertia の画面の移動にしない）。入力の形では出さない（ブラウザの離れる確かめが出るため） */}
      {!editing && (
        <Group gap="xs">
          <Button component="a" href={urls.csv} size="xs" variant="default" leftSection={<IconDownload size={14} />}>
            {t("sites.index.export_csv")}
          </Button>
          <Button component="a" href={urls.xlsx} size="xs" variant="default" leftSection={<IconDownload size={14} />}>
            {t("sites.index.export_xlsx")}
          </Button>
        </Group>
      )}
      <Card withBorder padding={0}>
        {sites.length === 0 ? (
          <EmptyState>
            {t("sites.index.empty")}
          </EmptyState>
        ) : (
          <Table.ScrollContainer minWidth={1100}>
            <Table highlightOnHover verticalSpacing="sm" horizontalSpacing="md" data-testid="study-sites">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={90}>{t("sites.fields.site_code")}</Table.Th>
                  <Table.Th>{t("sites.fields.name")}</Table.Th>
                  <Table.Th w={110}>{t("sites.fields.status")}</Table.Th>
                  {SITE_CHECKS.map((c) => (
                    <Table.Th key={c} w={110}>
                      {t(`sites.fields.${c}`)}
                    </Table.Th>
                  ))}
                  <Table.Th w={110}>{t("sites.fields.principal_investigator")}</Table.Th>
                  <Table.Th w={80}>{t("sites.fields.subjects")}</Table.Th>
                  <Table.Th w={110}>{t("sites.fields.open_queries")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {sites.map((s) => (
                  <Table.Tr key={s.id}>
                    <Table.Td>
                      <Anchor component={Link} href={s.url} fw={600}>
                        {s.site_code}
                      </Anchor>
                    </Table.Td>
                    <Table.Td>
                      {s.name}{" "}
                      <Text span size="xs" c="dimmed">
                        {s.institution_code}
                      </Text>
                    </Table.Td>
                    {editing && s.edit && s.edit.statuses.length > 1 ? (
                      cell(
                        s,
                        "status",
                        <NativeSelect
                          size="xs"
                          aria-label={`${s.site_code} ${t("sites.fields.status")}`}
                          data={s.edit.statuses}
                          value={changes?.[s.id]?.status ?? s.status_code}
                          onChange={(e) => setValue(s, "status", e.currentTarget.value)}
                        />,
                      )
                    ) : (
                      <Table.Td>
                        <Badge variant="light" color={SITE_STATUS_COLORS[s.status_code]}>
                          {s.status}
                        </Badge>
                      </Table.Td>
                    )}
                    {SITE_CHECKS.map((c) =>
                      editing && s.edit?.checks ? (
                        cell(
                          s,
                          c,
                          <Checkbox
                            aria-label={`${s.site_code} ${t(`sites.fields.${c}`)}`}
                            checked={changes?.[s.id]?.[c] ?? s[c]}
                            onChange={(e) => setValue(s, c, e.currentTarget.checked)}
                          />,
                        )
                      ) : (
                        <Table.Td key={c}>
                          <CheckMark done={s[c]} />
                        </Table.Td>
                      ),
                    )}
                    <Table.Td>{s.pi}</Table.Td>
                    <Table.Td>{s.subjects}</Table.Td>
                    <Table.Td>{s.open_queries}</Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
        )}
      </Card>
    </Stack>
  )
}

// 確認の印の表示（済・未）。詳細の画面も使う
export function CheckMark({ done }: { done: boolean }) {
  const t = useT()
  return (
    <Text span size="sm" c={done ? "teal.8" : "dimmed"} fw={done ? 600 : undefined}>
      {done ? t("sites.checked") : t("sites.unchecked")}
    </Text>
  )
}
