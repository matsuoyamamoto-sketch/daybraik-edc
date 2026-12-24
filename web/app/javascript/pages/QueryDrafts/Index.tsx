// AI のクエリの下書きの承認（DS-07 7.2・11 章）。既定は承認待ち（優先度・古い順）。行を選ぶと右に下書きのパネル:
// 文面の案・AI の判断理由・根拠（AI が読んだ値と今の値）を並べ、承認（文面を直してもよい。直した文面は相対日・盲検語を確かめる）か却下をする。
// 根拠の値が変わっていれば、サーバが承認せずに期限切れにしてお知らせを出す（決定 3）
import { router } from "@inertiajs/react"
import {
  Alert,
  Anchor,
  Badge,
  Button,
  Card,
  Divider,
  Drawer,
  Group,
  List,
  Loader,
  Pagination,
  Paper,
  Select,
  Stack,
  Table,
  Text,
  Textarea,
} from "@mantine/core"
import { IconAlertTriangle, IconExternalLink } from "@tabler/icons-react"
import { useEffect, useState } from "react"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import QueryTabs from "@/components/queries/QueryTabs"
import { alertOf, returnTo } from "@/components/queries/redirect"
import { useSending } from "@/hooks/useSending"
import { postJson } from "@/lib/http"
import { useT } from "@/lib/i18n"
import type { DraftDetail, DraftRow, DraftStatus, QueryDraftsIndexProps } from "@/types/queries"
import { SIDE_PANEL_STYLES } from "@/layout/shell"

const STATUS_COLORS: Record<DraftStatus, string> = {
  pending: "violet",
  approved: "teal",
  edited_approved: "teal",
  rejected: "gray",
  expired: "gray",
}
const PRIORITY_COLORS = { high: "red", normal: "blue", low: "gray" } as const

export default function QueryDraftsIndex({ tabs, filters, options, list, open_draft, urls }: QueryDraftsIndexProps) {
  const t = useT()
  const [target, setTarget] = useState<number | null>(open_draft)
  const pages = Math.max(1, Math.ceil(list.total / list.per_page))
  const visit = (status: string, page = 1) =>
    router.get(urls.index, { status, ...(page > 1 ? { page: String(page) } : {}) }, { preserveState: true, preserveScroll: page > 1 })

  return (
    <>
      <PageHeader title={t("queries.drafts.title")} description={t("queries.drafts.intro")} />
      <QueryTabs tabs={tabs} />
      <Card withBorder mb="md">
        <Select
          label={t("queries.index.status")}
          data={options.statuses}
          value={filters.status}
          onChange={(v) => v && visit(v)}
          allowDeselect={false}
          w={240}
        />
      </Card>
      <Card withBorder padding={0}>
        <Text size="sm" c="dimmed" px="md" py="xs">
          {t("queries.index.total", { n: list.total })}
        </Text>
        {list.rows.length === 0 ? (
          <EmptyState>
            {t("queries.drafts.index.empty")}
          </EmptyState>
        ) : (
          <Table.ScrollContainer minWidth={900}>
            <Table highlightOnHover verticalSpacing="xs" data-testid="drafts">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={80}>{t("queries.drafts.index.col_label")}</Table.Th>
                  <Table.Th w={80}>{t("queries.drafts.index.col_priority")}</Table.Th>
                  <Table.Th w={100}>{t("queries.drafts.index.col_subject")}</Table.Th>
                  <Table.Th w={240}>{t("queries.drafts.index.col_target")}</Table.Th>
                  <Table.Th>{t("queries.drafts.index.col_text")}</Table.Th>
                  <Table.Th w={120}>{t("queries.drafts.index.col_status")}</Table.Th>
                  <Table.Th w={70} ta="right">
                    {t("queries.drafts.index.col_age")}
                  </Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {list.rows.map((d) => (
                  <Table.Tr
                    key={d.id}
                    onClick={() => setTarget(d.id)}
                    style={{ cursor: "pointer" }}
                    bg={target === d.id ? "var(--mantine-color-violet-0)" : undefined}
                    data-testid={`draft-row-${d.id}`}
                  >
                    <Table.Td fw={600}>{d.label}</Table.Td>
                    <Table.Td>
                      <Badge color={PRIORITY_COLORS[d.priority]} variant="light" size="sm">
                        {d.priority_label}
                      </Badge>
                    </Table.Td>
                    <Table.Td className="edc-num">{d.subject_no}</Table.Td>
                    <Table.Td>
                      <Text size="sm">
                        {d.event}
                        {t("common.dot_wide")}
                        {d.form}
                      </Text>
                      <Text size="xs" c="dimmed">
                        {d.item}
                        {d.row > 1 ? `${t("common.dot_wide")}${t("queries.index.row", { n: d.row })}` : ""}
                      </Text>
                      <EntryStatusBadge d={d} testId={`draft-entry-status-${d.id}`} />
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm" lineClamp={2}>
                        {d.text}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      <Badge color={STATUS_COLORS[d.status]} variant="light">
                        {d.status_label}
                      </Badge>
                    </Table.Td>
                    <Table.Td ta="right" className="edc-num">
                      {t("queries.index.age_days", { n: d.age_days })}
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
        )}
        {pages > 1 && (
          <Group justify="center" p="sm">
            <Pagination total={pages} value={list.page} onChange={(p) => visit(filters.status, p)} />
          </Group>
        )}
      </Card>
      <DraftPanel id={target} baseUrl={urls.index} checkTextUrl={urls.check_text} onClose={() => setTarget(null)} />
    </>
  )
}

function DraftPanel({ id, baseUrl, checkTextUrl, onClose }: { id: number | null; baseUrl: string; checkTextUrl: string; onClose: () => void }) {
  const t = useT()
  const [draft, setDraft] = useState<DraftDetail | null>(null)
  const [failed, setFailed] = useState(false)
  const [version, setVersion] = useState(0)

  useEffect(() => setDraft(null), [id])
  useEffect(() => {
    if (id === null) return
    const controller = new AbortController()
    setFailed(false)
    fetch(`${baseUrl}/${id}`, { headers: { Accept: "application/json" }, credentials: "same-origin", signal: controller.signal })
      .then((r) => (r.ok ? r.json() : Promise.reject(new Error(String(r.status)))))
      .then((body: { draft: DraftDetail }) => setDraft(body.draft))
      .catch((e: unknown) => {
        if (!(e instanceof DOMException && e.name === "AbortError")) setFailed(true)
      })
    return () => controller.abort()
  }, [baseUrl, id, version])

  return (
    <Drawer
      opened={id !== null}
      onClose={onClose}
      position="right"
      size={560}
      withOverlay={false}
      lockScroll={false}
      trapFocus={false}
      closeOnClickOutside={false}
      title={draft ? draft.label : t("queries.drafts.title")}
      styles={SIDE_PANEL_STYLES}
      shadow="xl"
    >
      {failed && (
        <Alert color="red" variant="light">
          {t("queries.drafts.panel.load_failed")}
        </Alert>
      )}
      {!failed && draft === null && (
        <Group gap="xs">
          <Loader size="sm" />
          <Text size="sm" c="dimmed">
            {t("queries.drafts.panel.loading")}
          </Text>
        </Group>
      )}
      {draft && <DraftBody key={`${draft.id}-${draft.status}`} draft={draft} checkTextUrl={checkTextUrl} onDone={() => setVersion((v) => v + 1)} />}
    </Drawer>
  )
}

type Warning = { code: string; message: string }

function DraftBody({ draft: d, checkTextUrl, onDone }: { draft: DraftDetail; checkTextUrl: string; onDone: () => void }) {
  const t = useT()
  const [textJa, setTextJa] = useState(d.text_ja ?? "")
  const [textEn, setTextEn] = useState(d.text_en ?? "")
  const [warnings, setWarnings] = useState<Warning[] | null>(null)
  const [reason, setReason] = useState("")
  const { sending, setSending, post } = useSending()
  const [error, setError] = useState<string | null>(null)
  const edited = textJa.trim() !== (d.text_ja ?? "").trim() || textEn.trim() !== (d.text_en ?? "").trim()
  const pending = d.status === "pending"

  const send = (url: string, data: Record<string, unknown>) => {
    setError(null)
    post(
      url,
      { ...data, return_to: returnTo() },
      {
        preserveScroll: true,
        preserveState: true,
        onSuccess: (page) => {
          const alert = alertOf(page)
          if (alert) setError(alert)
          onDone()
        },
      },
    )
  }
  const approve = (confirm: boolean) =>
    send(d.urls.approve, { text_ja: textJa, ...(textEn.trim() ? { text_en: textEn } : {}), confirm_warnings: confirm })

  // 直した文面だけ、相対日・盲検語を確かめてから承認する（DS-07 8 章。承認のときもサーバが確かめる）
  const check = () => {
    if (!edited) return approve(false)
    setSending(true)
    Promise.all([textJa, textEn].filter((x) => x.trim()).map((text) => postJson<{ warnings: Warning[] }>(checkTextUrl, { text })))
      .then((results) => {
        setSending(false)
        const found = results.flatMap((r) => r.warnings).filter((w, i, all) => all.findIndex((x) => x.code === w.code) === i)
        if (found.length > 0) setWarnings(found)
        else approve(false)
      })
      .catch(() => {
        setSending(false)
        setError(t("queries.drafts.panel.load_failed"))
      })
  }

  return (
    <Stack gap="md" data-testid={`draft-${d.id}`}>
      <Group gap="xs">
        <Badge color={STATUS_COLORS[d.status]} variant="light" data-testid="draft-status">
          {d.status_label}
        </Badge>
        <Badge color={PRIORITY_COLORS[d.priority]} variant="outline">
          {d.priority_label}
        </Badge>
        <EntryStatusBadge d={d} testId="draft-entry-status" />
        <Text size="sm" c="dimmed">
          {t("queries.index.age_days", { n: d.age_days })}
        </Text>
      </Group>
      <div>
        <Text size="sm" fw={600}>
          {[d.subject_no, d.event, d.form, d.item].join(t("common.dot_wide"))}
          {d.row > 1 ? `${t("common.dot_wide")}${t("queries.index.row", { n: d.row })}` : ""}
        </Text>
        {d.value && (
          <Text size="sm">
            {t("queries.drafts.panel.value")}: <b>{d.value.text}</b>
          </Text>
        )}
        {d.check && (
          <Text size="xs" c="dimmed">
            {t("queries.drafts.panel.check")}: {d.check}
          </Text>
        )}
      </div>
      <Paper withBorder p="sm" bg="gray.0">
        <Text size="xs" fw={700} c="dimmed" mb={4}>
          {t("queries.drafts.panel.reason")}
        </Text>
        <Text size="sm" style={{ whiteSpace: "pre-wrap" }} data-testid="draft-reason">
          {d.reason}
        </Text>
      </Paper>
      <div>
        <Text size="xs" fw={700} c="dimmed" mb={4}>
          {t("queries.drafts.panel.evidence")}
        </Text>
        <Table withTableBorder verticalSpacing={4} fz="sm" data-testid="draft-evidence">
          <Table.Thead>
            <Table.Tr>
              <Table.Th>{t("queries.drafts.panel.point")}</Table.Th>
              <Table.Th w={110}>{t("queries.drafts.panel.seen")}</Table.Th>
              <Table.Th w={130}>{t("queries.drafts.panel.now")}</Table.Th>
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {d.evidence.map((e, i) => (
              <Table.Tr key={i}>
                <Table.Td>{e.point}</Table.Td>
                <Table.Td>{e.seen}</Table.Td>
                <Table.Td>
                  <Group gap={4} wrap="nowrap">
                    <span>{e.now ?? "—"}</span>
                    {e.changed && (
                      <Badge color="red" size="xs" variant="light">
                        {t("queries.drafts.panel.changed")}
                      </Badge>
                    )}
                  </Group>
                </Table.Td>
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      </div>
      {pending && d.actions.includes("approve") ? (
        <Stack gap="xs">
          <Textarea
            label={t("queries.drafts.panel.text_ja")}
            description={t("queries.drafts.panel.text_hint")}
            value={textJa}
            onChange={(e) => {
              setTextJa(e.currentTarget.value)
              setWarnings(null)
            }}
            autosize
            minRows={2}
            maxLength={2000}
            data-testid="draft-text-ja"
          />
          {(d.text_en || textEn) && (
            <Textarea
              label={t("queries.drafts.panel.text_en")}
              value={textEn}
              onChange={(e) => {
                setTextEn(e.currentTarget.value)
                setWarnings(null)
              }}
              autosize
              minRows={2}
              maxLength={2000}
              data-testid="draft-text-en"
            />
          )}
          {warnings && (
            <Alert color="yellow" variant="light" title={t("queries.panel.warnings_title")} icon={<IconAlertTriangle size={16} />}>
              <List size="sm" spacing={2}>
                {warnings.map((w) => (
                  <List.Item key={w.code}>{w.message}</List.Item>
                ))}
              </List>
            </Alert>
          )}
          {error && (
            <Alert color="red" variant="light" py={6} data-testid="draft-error">
              {error}
            </Alert>
          )}
          <Group justify="flex-end">
            {warnings ? (
              <Button color="orange" onClick={() => approve(true)} loading={sending} data-testid="draft-approve-confirm">
                {t("queries.drafts.panel.approve_anyway")}
              </Button>
            ) : (
              <Button color="teal" onClick={check} loading={sending} disabled={textJa.trim().length < 2} data-testid="draft-approve">
                {edited ? t("queries.drafts.panel.approve_edited") : t("queries.drafts.panel.approve")}
              </Button>
            )}
          </Group>
          <Divider my="xs" />
          <Textarea
            label={t("queries.drafts.panel.reject_reason")}
            description={t("queries.drafts.panel.reject_hint")}
            value={reason}
            onChange={(e) => setReason(e.currentTarget.value)}
            autosize
            minRows={2}
            maxLength={2000}
            data-testid="draft-reject-reason"
          />
          <Group justify="flex-end">
            <Button
              color="red"
              variant="light"
              onClick={() => send(d.urls.reject, { reason })}
              loading={sending}
              disabled={reason.trim().length < 2}
              data-testid="draft-reject"
            >
              {t("queries.drafts.panel.reject")}
            </Button>
          </Group>
        </Stack>
      ) : (
        <Stack gap={4}>
          {d.text && (
            <Text size="sm" style={{ whiteSpace: "pre-wrap" }}>
              {d.text}
            </Text>
          )}
          {error && (
            <Alert color="red" variant="light" py={6} data-testid="draft-error">
              {error}
            </Alert>
          )}
          {d.decided_by && (
            <Text size="xs" c="dimmed">
              {t("queries.drafts.panel.decided", { name: d.decided_by })}
              {t("common.dot_wide")}
              {d.decided_at && new Date(d.decided_at).toLocaleString()}
            </Text>
          )}
          {d.reject_reason && <Text size="sm">{d.reject_reason}</Text>}
          {d.expire_reason && <Text size="sm">{d.expire_reason}</Text>}
          {d.query_label && (
            <Text size="sm">
              {t("queries.drafts.panel.query")}: <b>{d.query_label}</b>
            </Text>
          )}
        </Stack>
      )}
      <Group justify="space-between" mt={4}>
        <Stack gap={0}>
          <Text size="xs" c="dimmed">
            {d.created_by ? t("queries.drafts.panel.created_by", { name: d.created_by }) : null}
          </Text>
          <Text size="xs" c="dimmed" ff="monospace">
            {t("queries.drafts.panel.mcp_id")}: {d.mcp_id}
            {t("common.dot_wide")}
            {t("queries.drafts.panel.plan_id")}: {d.mcp_plan_id}
          </Text>
        </Stack>
        {/* 新しいタブで開く（下書きの一覧と選んだ下書きを残したまま確かめる。2026-12-13 のユーザーの要望） */}
        <Anchor href={d.form_url} target="_blank" rel="noopener noreferrer" size="xs" data-testid="draft-open-form">
          <Group gap={2}>
            {t("queries.drafts.panel.open_form")}
            <IconExternalLink size={12} />
          </Group>
        </Anchor>
      </Group>
    </Stack>
  )
}

// 対象のフォーム（行ごとのフォームは行）の今の入力の状態。DM は一時保存のデータにも下書きを作るため、承認の前に分かるようにする
// （2026-12-15 のユーザーの要望。色は入力画面の行のバッジと同じ）
function EntryStatusBadge({ d, testId }: { d: DraftRow; testId: string }) {
  return (
    <Badge size="sm" variant="light" color={d.entry_status === "complete" ? "teal" : "yellow"} data-testid={testId}>
      {d.entry_status_label}
    </Badge>
  )
}
