// 自分の出力の依頼の一覧（DS-12 7 章）。試験の出力の画面と、全体の監査証跡の画面の「出力」のタブ（15-6）が使う。
// 作成中（処理待ち・記録中）の依頼があれば 5 秒ごとに読み直し、行に動く帯と依頼からの経過時間を出す
// （本当の進み具合は出さない。作成は 1 つのトランザクションの中で進むため。2026-12-14 のユーザーの決定）
import { router } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Code, CopyButton, Group, Progress, Stack, Table, Text, Title } from "@mantine/core"
import { IconDownload, IconKey, IconLoader2 } from "@tabler/icons-react"
import { useEffect, useState } from "react"
import EmptyState from "@/components/EmptyState"
import { HttpError, postJson } from "@/lib/http"
import { type Translate, useT } from "@/lib/i18n"
import type { ExportJob } from "@/types/exports"

export const POLL_MS = 5000

const STATUS_COLORS: Record<ExportJob["status"], string> = {
  queued: "gray",
  recording: "blue",
  done: "teal",
  expired: "gray",
  failed: "red",
}

export function formatBytes(n: number): string {
  if (n < 1024) return `${n} B`
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`
  return `${(n / 1024 / 1024).toFixed(1)} MB`
}

// 経過秒の文（1 分未満は秒、それ以上は分と秒）
export function elapsedText(t: Translate, seconds: number): string {
  const s = Math.max(0, Math.floor(seconds))
  return s < 60 ? t("exports.elapsed_sec", { s }) : t("exports.elapsed_min", { m: Math.floor(s / 60), s: s % 60 })
}

// サーバが渡した経過秒から、画面の上で 1 秒ごとに進める（読み直しで渡し直す）
function useElapsed(base: number | null): number | null {
  const [start, setStart] = useState(() => Date.now())
  const [now, setNow] = useState(() => Date.now())
  useEffect(() => {
    setStart(Date.now())
    setNow(Date.now())
    if (base === null) return
    const id = window.setInterval(() => setNow(Date.now()), 1000)
    return () => window.clearInterval(id)
  }, [base])
  return base === null ? null : base + Math.floor((now - start) / 1000)
}

export default function ExportJobsTable({ jobs, poll }: { jobs: ExportJob[]; poll: boolean }) {
  const t = useT()

  useEffect(() => {
    if (!poll) return
    const id = window.setInterval(() => {
      if (!document.hidden) router.reload({ only: ["jobs", "poll"] })
    }, POLL_MS)
    return () => window.clearInterval(id)
  }, [poll])

  return (
    <>
      <Title order={3} size="h4" mb={4}>
        {t("exports.list")}
      </Title>
      <Text size="sm" c="dimmed" mb="sm">
        {t("exports.list_help")}
        <br />
        {t("exports.zip_help")}
      </Text>
      {poll && (
        <Alert color="blue" variant="light" mb="sm" icon={<IconLoader2 size={16} />} data-testid="export-polling">
          {t("exports.polling")}
        </Alert>
      )}
      <Card withBorder padding={0}>
        {jobs.length === 0 ? (
          <EmptyState>
            {t("exports.empty")}
          </EmptyState>
        ) : (
          <Table verticalSpacing="xs" className="edc-badge-full" data-testid="export-jobs">
            <Table.Thead>
              <Table.Tr>
                <Table.Th w={160}>{t("exports.cols.requested_at")}</Table.Th>
                <Table.Th>{t("exports.cols.kind")}</Table.Th>
                <Table.Th>{t("exports.cols.conditions")}</Table.Th>
                <Table.Th w={130}>{t("exports.cols.status")}</Table.Th>
                <Table.Th w={180}>{t("exports.cols.snapshot_at")}</Table.Th>
                <Table.Th w={160}>{t("exports.cols.expires_at")}</Table.Th>
                <Table.Th>{t("exports.cols.files")}</Table.Th>
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {jobs.map((j) => (
                <JobRow key={j.id} job={j} />
              ))}
            </Table.Tbody>
          </Table>
        )}
      </Card>
    </>
  )
}

// zip のパスワード（DS-12 7.7）。押したときだけ取りに行き（表示はアクセスログに残る）、画面の中だけに持つ（隠す・画面を離れると消える）
function ZipPassword({ url }: { url: string }) {
  const t = useT()
  const [password, setPassword] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  const show = async () => {
    setBusy(true)
    setError(null)
    try {
      setPassword((await postJson<{ password: string }>(url, {})).password)
    } catch (e) {
      setError(messageOf(e) ?? t("exports.password.failed"))
    } finally {
      setBusy(false)
    }
  }

  if (password === null) {
    return (
      <>
        <Group>
          <Button variant="subtle" size="compact-xs" leftSection={<IconKey size={14} />} loading={busy} onClick={show} data-testid="export-password-show">
            {t("exports.password.show")}
          </Button>
        </Group>
        {error && (
          <Text size="xs" c="red" role="alert">
            {error}
          </Text>
        )}
      </>
    )
  }
  return (
    <Stack gap={2}>
      <Group gap={6}>
        <Code data-testid="export-password">{password}</Code>
        <CopyButton value={password}>
          {({ copied, copy }) => (
            <Button variant="subtle" size="compact-xs" onClick={copy}>
              {t(copied ? "exports.password.copied" : "exports.password.copy")}
            </Button>
          )}
        </CopyButton>
        <Button variant="subtle" color="gray" size="compact-xs" onClick={() => setPassword(null)}>
          {t("exports.password.hide")}
        </Button>
      </Group>
      <Text size="xs" c="dimmed">
        {t("exports.password.note")}
      </Text>
    </Stack>
  )
}

// DB の規則で断られたときの文（422 の JSON）。ほかの失敗は null
function messageOf(e: unknown): string | null {
  if (!(e instanceof HttpError) || e.status !== 422) return null
  try {
    return (JSON.parse(e.message) as { message?: string }).message ?? null
  } catch {
    return null
  }
}

function JobRow({ job }: { job: ExportJob }) {
  const t = useT()
  const elapsed = useElapsed(job.elapsed)
  return (
    <Table.Tr data-testid={`export-job-${job.number}`}>
      <Table.Td className="edc-num">{job.requested_at}</Table.Td>
      <Table.Td>
        <Text size="sm">
          {job.kind_label}{t("common.paren", { text: job.formats.join(t("common.dot")) })}
        </Text>
        <Text size="xs" c="dimmed" ff="monospace">
          {job.number}
        </Text>
      </Table.Td>
      <Table.Td>
        <Text size="sm">{job.conditions}</Text>
        {job.identifiable && (
          <Badge color="orange" variant="light" size="sm">
            {t("exports.identifiable_badge")}
          </Badge>
        )}
      </Table.Td>
      <Table.Td>
        <Badge color={STATUS_COLORS[job.status]} variant="light" data-testid="export-status">
          {job.status_label}
        </Badge>
        {elapsed !== null && (
          <Stack gap={2} mt={6} data-testid="export-progress">
            <Progress value={100} striped animated size="sm" aria-label={job.status_label} />
            <Text size="xs" c="dimmed" className="edc-num">
              {elapsedText(t, elapsed)}
            </Text>
          </Stack>
        )}
      </Table.Td>
      <Table.Td className="edc-num">{job.snapshot_at ?? "—"}</Table.Td>
      <Table.Td className="edc-num">{job.expires_at ?? "—"}</Table.Td>
      <Table.Td>
        {job.status === "failed" && job.error && (
          <Text size="xs" c="red" style={{ wordBreak: "break-all" }}>
            {job.error}
          </Text>
        )}
        <Stack gap={2}>
          {job.files.map((f) => (
            <Group key={f.name} gap={6} wrap="nowrap">
              <IconDownload size={14} />
              <Anchor href={f.url} size="sm" data-testid="export-file">
                {f.name}
              </Anchor>
              <Text size="xs" c="dimmed">
                {f.name.endsWith(".zip") ? `${t("exports.rows", { count: f.rows })}${t("common.dot")}` : ""}
                {formatBytes(f.bytes)}
              </Text>
            </Group>
          ))}
          {job.password_url && <ZipPassword url={job.password_url} />}
          {job.warnings > 0 && (
            <Text size="xs" c="orange">
              {t("exports.warnings", { count: job.warnings })}
            </Text>
          )}
        </Stack>
      </Table.Td>
    </Table.Tr>
  )
}
