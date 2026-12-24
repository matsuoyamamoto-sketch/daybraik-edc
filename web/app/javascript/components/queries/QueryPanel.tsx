// クエリのやりとりのパネル（DS-07 11 章、決定 13）。画面の右から出る（重ねの幕なし。フォームの値を直しながら回答できる）。
// フォーム入力の項目の印（その項目のクエリすべて）と、クエリ一覧の行（その 1 件）から開く。
// 値は JSON で読み（threads）、送信は Inertia で送った画面へ戻す。成功ならパネルを読み直し、失敗なら入力を残してお知らせを出す
import {
  Accordion,
  Alert,
  Anchor,
  Badge,
  Button,
  Drawer,
  Group,
  List,
  Loader,
  Paper,
  SegmentedControl,
  Stack,
  Text,
  Textarea,
  Timeline,
} from "@mantine/core"
import { IconAlertTriangle, IconExternalLink } from "@tabler/icons-react"
import { useEffect, useState } from "react"
import { alertOf, returnTo } from "@/components/queries/redirect"
import { useSending } from "@/hooks/useSending"
import { SIDE_PANEL_STYLES } from "@/layout/shell"
import { postJson } from "@/lib/http"
import { useT } from "@/lib/i18n"
import type { QueryAction, QueryPanelTarget, QueryThread } from "@/types/queries"

export const QUERY_STATUS_COLORS: Record<string, string> = { open: "orange", answered: "blue", closed: "gray", cancelled: "gray" }

type Props = {
  target: QueryPanelTarget | null
  threadsUrl: string
  raiseUrl?: string
  checkTextUrl?: string
  showFormLink?: boolean
  onClose: () => void
}

// 窓の幅（入力画面は広い画面で本文の右をこの幅だけ空ける。段階 24-3）
export const QUERY_PANEL_WIDTH = 480

export default function QueryPanel({ target, threadsUrl, raiseUrl, checkTextUrl, showFormLink, onClose }: Props) {
  const t = useT()
  const [threads, setThreads] = useState<QueryThread[] | null>(null)
  const [failed, setFailed] = useState(false)
  const [version, setVersion] = useState(0)

  // 対象が変わったら前の対象のやりとりを消す（読み直し（version）では消さずに置き換える）
  useEffect(() => setThreads(null), [target])

  useEffect(() => {
    if (!target) return
    const controller = new AbortController()
    setFailed(false)
    const query =
      target.kind === "query"
        ? new URLSearchParams({ id: String(target.id) })
        : new URLSearchParams({ form_instance_id: String(target.formInstanceId), group: target.group, row: String(target.row), item: target.item })
    fetch(`${threadsUrl}?${query.toString()}`, { headers: { Accept: "application/json" }, credentials: "same-origin", signal: controller.signal })
      .then((r) => (r.ok ? r.json() : Promise.reject(new Error(String(r.status)))))
      .then((body: { threads: QueryThread[] }) => setThreads(body.threads))
      .catch((e: unknown) => {
        if (!(e instanceof DOMException && e.name === "AbortError")) setFailed(true)
      })
    return () => controller.abort()
  }, [threadsUrl, target, version])

  const reload = () => setVersion((v) => v + 1)
  const title =
    target?.kind === "item" ? t("queries.panel.title_item", { item: target.label }) : (threads?.[0]?.label ?? t("queries.title"))
  const unresolved = threads?.filter((q) => q.status === "open" || q.status === "answered") ?? []
  const closed = threads?.filter((q) => q.status === "closed" || q.status === "cancelled") ?? []

  return (
    <Drawer
      opened={target !== null}
      onClose={onClose}
      position="right"
      size={QUERY_PANEL_WIDTH}
      withOverlay={false}
      lockScroll={false}
      trapFocus={false}
      closeOnClickOutside={false}
      title={title}
      // ヘッダーの下から開く（段階 24-4。ヘッダーの環境の印・利用者のメニューを隠さない）
      styles={SIDE_PANEL_STYLES}
      shadow="xl"
      data-testid="query-panel"
    >
      <Stack gap="md">
        {failed && (
          <Alert color="red" variant="light">
            {t("queries.panel.load_failed")}
          </Alert>
        )}
        {!failed && threads === null && (
          <Group gap="xs">
            <Loader size="sm" />
            <Text size="sm" c="dimmed">
              {t("queries.panel.loading")}
            </Text>
          </Group>
        )}
        {threads?.length === 0 && (
          <Text size="sm" c="dimmed">
            {t("queries.panel.none")}
          </Text>
        )}
        {unresolved.map((q) => (
          <ThreadCard key={q.id} thread={q} showFormLink={showFormLink} onDone={reload} />
        ))}
        {target?.kind === "item" && target.canRaise && raiseUrl && checkTextUrl && (
          <NewQuery target={target} raiseUrl={raiseUrl} checkTextUrl={checkTextUrl} onDone={reload} />
        )}
        {closed.length > 0 &&
          (target?.kind === "query" ? (
            closed.map((q) => <ThreadCard key={q.id} thread={q} showFormLink={showFormLink} onDone={reload} />)
          ) : (
            <Accordion variant="contained">
              <Accordion.Item value="closed">
                <Accordion.Control>
                  {t("queries.panel.closed_queries")}
                  {t("common.paren", { text: closed.length })}
                </Accordion.Control>
                <Accordion.Panel>
                  <Stack gap="sm">
                    {closed.map((q) => (
                      <ThreadCard key={q.id} thread={q} showFormLink={showFormLink} onDone={reload} />
                    ))}
                  </Stack>
                </Accordion.Panel>
              </Accordion.Item>
            </Accordion>
          ))}
      </Stack>
    </Drawer>
  )
}

function ThreadCard({ thread: q, showFormLink, onDone }: { thread: QueryThread; showFormLink?: boolean; onDone: () => void }) {
  const t = useT()
  return (
    <Paper withBorder p="sm" radius="sm" data-testid={`query-${q.id}`}>
      <Stack gap="xs">
        <Group justify="space-between" wrap="nowrap">
          <Group gap="xs">
            <Text fw={700}>{q.label}</Text>
            <Badge color={QUERY_STATUS_COLORS[q.status] ?? "gray"} variant="light" data-testid="query-status">
              {q.status_label}
            </Badge>
            <Badge color="gray" variant="outline">
              {q.origin_label}
            </Badge>
          </Group>
          <Text size="sm" c="dimmed">
            {t("queries.index.age_days", { n: q.age_days })}
          </Text>
        </Group>
        <Text size="sm" c="dimmed">
          {[q.subject_no, q.event, q.form, q.item].join(t("common.dot_wide"))}
          {q.row > 1 ? `${t("common.dot_wide")}${t("queries.index.row", { n: q.row })}` : ""}
        </Text>
        {q.value && (
          <Text size="sm">
            {t("queries.panel.value")}: <b>{q.value.text}</b>
          </Text>
        )}
        {q.check && (
          <Text size="xs" c="dimmed">
            {t("queries.panel.check")}: {q.check}
          </Text>
        )}
        {q.deviation && q.actions.includes("data_correct") && (
          <Alert color="orange" variant="light" py={6} icon={<IconAlertTriangle size={16} />}>
            {t("queries.panel.deviation")}
          </Alert>
        )}
        <Timeline bulletSize={14} lineWidth={2} mt="xs">
          {q.messages.map((m, i) => (
            <Timeline.Item key={i} title={<Text size="sm" fw={600}>{m.label}</Text>}>
              <Text size="xs" c="dimmed">
                {m.system ? t("queries.panel.system_author") : (m.author ?? "")}
                {t("common.dot_wide")}
                {new Date(m.at).toLocaleString()}
              </Text>
              {m.body && (
                <Text size="sm" style={{ whiteSpace: "pre-wrap" }}>
                  {m.body}
                </Text>
              )}
            </Timeline.Item>
          ))}
        </Timeline>
        {q.actions.length > 0 && <ActionForm thread={q} onDone={onDone} />}
        <Group justify="space-between" mt={4}>
          <Text size="xs" c="dimmed" ff="monospace">
            {t("queries.panel.mcp_id")}: {q.mcp_id}
          </Text>
          {showFormLink && (
            // 新しいタブで開く（一覧と選んだクエリを残したまま確かめる。2026-12-13 のユーザーの要望）
            <Anchor href={q.form_url} target="_blank" rel="noopener noreferrer" size="xs" data-testid={`query-${q.id}-open-form`}>
              <Group gap={2}>
                {t("queries.panel.open_form")}
                <IconExternalLink size={12} />
              </Group>
            </Anchor>
          )}
        </Group>
      </Stack>
    </Paper>
  )
}

function ActionForm({ thread: q, onDone }: { thread: QueryThread; onDone: () => void }) {
  const t = useT()
  const [action, setAction] = useState<QueryAction>(q.actions[0])
  const [body, setBody] = useState("")
  const { sending, post } = useSending()
  const [error, setError] = useState<string | null>(null)
  const current = q.actions.includes(action) ? action : q.actions[0]

  const submit = () => {
    setError(null)
    post(
      q.urls.respond,
      { kind: current, body, return_to: returnTo() },
      {
        preserveScroll: true,
        preserveState: true,
        onSuccess: (page) => {
          const alert = alertOf(page)
          if (alert) return setError(alert)
          setBody("")
          onDone()
        },
      },
    )
  }

  return (
    <Stack gap="xs" mt="xs">
      {q.actions.length > 1 && (
        <SegmentedControl
          size="xs"
          value={current}
          onChange={(v) => setAction(v as QueryAction)}
          data={q.actions.map((a) => ({ value: a, label: t(`queries.panel.actions.${a}`) }))}
          aria-label={t("queries.panel.action")}
        />
      )}
      <Textarea
        label={t(`queries.panel.body.${current}`)}
        value={body}
        onChange={(e) => setBody(e.currentTarget.value)}
        autosize
        minRows={2}
        maxLength={2000}
        withAsterisk
        data-testid={`query-${q.id}-body`}
      />
      {error && (
        <Alert color="red" variant="light" py={6}>
          {error}
        </Alert>
      )}
      <Group justify="flex-end">
        <Button
          size="xs"
          color={current === "cancel" ? "red" : "navy"}
          onClick={submit}
          loading={sending}
          disabled={body.trim().length < 2}
          data-testid={`query-${q.id}-submit`}
        >
          {q.actions.length > 1 ? t(`queries.panel.actions.${current}`) : t("queries.panel.submit")}
        </Button>
      </Group>
    </Stack>
  )
}

type Warning = { code: string; message: string }

function NewQuery({ target, raiseUrl, checkTextUrl, onDone }: {
  target: Extract<QueryPanelTarget, { kind: "item" }>
  raiseUrl: string
  checkTextUrl: string
  onDone: () => void
}) {
  const t = useT()
  const [text, setText] = useState("")
  const [warnings, setWarnings] = useState<Warning[] | null>(null)
  const { sending, setSending, post } = useSending()
  const [error, setError] = useState<string | null>(null)

  const raise = (confirm: boolean) => {
    setError(null)
    post(
      raiseUrl,
      {
        form_instance_id: target.formInstanceId,
        group: target.group,
        row: target.row,
        item: target.item,
        text,
        confirm_warnings: confirm,
        return_to: returnTo(),
      },
      {
        preserveScroll: true,
        preserveState: true,
        onSuccess: (page) => {
          const alert = alertOf(page)
          if (alert) return setError(alert)
          setText("")
          setWarnings(null)
          onDone()
        },
      },
    )
  }

  // 相対日・盲検語の警告は、確かめてから出す（DS-07 8 章。発行のときもサーバが確かめる）
  const check = () => {
    setSending(true)
    postJson<{ warnings: Warning[] }>(checkTextUrl, { text })
      .then((r) => {
        setSending(false)
        if (r.warnings.length > 0) setWarnings(r.warnings)
        else raise(false)
      })
      .catch(() => {
        setSending(false)
        setError(t("queries.panel.load_failed"))
      })
  }

  return (
    <Paper withBorder p="sm" radius="sm" bg="gray.0">
      <Stack gap="xs">
        <Text fw={600} size="sm">
          {t("queries.panel.new_query")}
        </Text>
        <Textarea
          label={t("queries.panel.new_query_text")}
          description={t("queries.panel.new_query_hint")}
          value={text}
          onChange={(e) => {
            setText(e.currentTarget.value)
            setWarnings(null)
          }}
          autosize
          minRows={2}
          maxLength={2000}
          withAsterisk
          data-testid="query-new-text"
        />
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
          <Alert color="red" variant="light" py={6}>
            {error}
          </Alert>
        )}
        <Group justify="flex-end">
          {warnings ? (
            <Button size="xs" color="orange" onClick={() => raise(true)} loading={sending} data-testid="query-raise-confirm">
              {t("queries.panel.raise_anyway")}
            </Button>
          ) : (
            <Button size="xs" color="navy" onClick={check} loading={sending} disabled={text.trim().length < 2} data-testid="query-raise">
              {t("queries.panel.raise")}
            </Button>
          )}
        </Group>
      </Stack>
    </Paper>
  )
}
