// 「終了とアーカイブ」の画面（DS-13 6 章。段階 16 の 16-1。2026-12-18 のユーザーの選択でサイドバーの独立した画面、キーオープンの下）。
// 試験の状態と保存期間、終了の条件（9 つ）、申請（理由。署名なし）→ 別の人の承認（コメント任意・電子署名）か却下（理由）、
// 申請した本人の取り下げ、アーカイブの状態、申請の履歴。終了した試験は再開を申請できる。
// 16-2: アーカイブの作成の進み具合（作成中は 5 秒ごとに読み直す）・結果（抽出時点・ファイル数・行数・manifest の SHA-256・検証の結果）と、
// 失敗した後の作り直し（確かめの窓）
// 16-4: 検証済みのアーカイブの確定の申請（終了した試験では再開と確定から種類を選ぶ）と承認（署名の窓に抽出時点・manifest と表の要約値の
// SHA-256・満了日）。確定の後は、DB からの削除の前提（保持期限の記録・連鎖の検証・署名の検証・外部保管）と削除の進み具合を出す
import { Link, router } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Group, Radio, Stack, Table, Text, Textarea, Title } from "@mantine/core"
import { IconCircleCheck, IconCircleX, IconRefresh, IconSend, IconSignature, IconX } from "@tabler/icons-react"
import { useEffect, useState, type ReactNode } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import InfoTable from "@/components/InfoTable"
import PageHeader from "@/components/PageHeader"
import PostButton from "@/components/PostButton"
import SignDialog from "@/components/review/SignDialog"
import { usePageErrors } from "@/hooks/usePageErrors"
import { useSending } from "@/hooks/useSending"
import { useT, type Translate } from "@/lib/i18n"
import { STUDY_STATUS_COLORS } from "@/lib/studyStatus"
import type { ArchiveInfo, ArchiveStatus, LifecycleEntry, LifecycleProps, LifecycleStatus, RequestKind } from "@/types/lifecycle"

const STATUS_COLORS: Record<LifecycleStatus, string> = { pending: "orange", approved: "teal", rejected: "red", withdrawn: "gray" }
const ARCHIVE_COLORS: Partial<Record<ArchiveStatus, string>> = {
  requested: "orange",
  built: "blue",
  verified: "teal",
  finalized: "indigo",
  purging: "orange",
  purged: "gray",
  failed: "red",
  void: "gray",
}
const REQUEST_COLORS: Record<RequestKind, string> = { close: "orange", reopen: "blue", finalize: "indigo" }
type SignKind = "close" | "reopen" | "finalize"
const REASON_MIN = 5
const POLL_MS = 5000
const BUILDING: ArchiveStatus[] = ["requested", "built"]

type Props = { study: { id: number; oid: string }; lifecycle: LifecycleProps }

export default function LifecycleIndex({ study, lifecycle: l }: Props) {
  const t = useT()
  const errors = usePageErrors()
  const [reason, setReason] = useState("")
  const [comment, setComment] = useState("")
  const [requesting, setRequesting] = useState(false)
  const [rejecting, setRejecting] = useState(false)
  const [signing, setSigning] = useState(false)
  const [retrying, setRetrying] = useState(false)
  const [chosen, setChosen] = useState<RequestKind | null>(null)
  const { sending: busy, post } = useSending()
  const building = l.archive !== null && BUILDING.includes(l.archive.status)
  // 確定の後に保持期限を記録するまでと、DB から削除している間も読み直す（どちらもすぐ進む。検証と外部保管は毎日の定期処理なので待たない）
  const lockPending = l.archive?.status === "finalized" && l.archive.purge_readiness?.find((r) => r.name === "object_lock")?.ok === false
  const polling = building || lockPending || l.archive?.status === "purging"
  // 申請できる種類が 1 つならそれ、複数（終了した試験の確定と再開）なら選んだもの
  const kinds = l.can_request
  const reqKind = kinds.length === 1 ? kinds[0] : chosen && kinds.includes(chosen) ? chosen : null

  useEffect(() => {
    if (!polling) return
    const id = window.setInterval(() => {
      if (!document.hidden) router.reload({ only: ["lifecycle"] })
    }, POLL_MS)
    return () => window.clearInterval(id)
  }, [polling])
  const current = l.current
  const kind: SignKind = current?.kind === "reopen" || current?.kind === "finalize" ? current.kind : "close"
  const target =
    kind === "close"
      ? t("lifecycle.sign_target_close", { study: study.oid, years: l.retention_years, date: l.retain_until_preview })
      : kind === "finalize"
        ? t("lifecycle.sign_target_finalize", { study: study.oid, archive: l.archive?.number ?? "" })
        : t("lifecycle.sign_target_reopen", { study: study.oid })

  const submitRequest = () => {
    if (!reqKind) return
    post(l.urls.request, { kind: reqKind, reason }, {
      preserveScroll: true,
      onSuccess: () => {
        setReason("")
        setChosen(null)
      },
      onFinish: () => setRequesting(false),
    })
  }
  const retryArchive = () => {
    const url = l.archive?.retry_url
    if (!url) return
    post(url, {}, { preserveScroll: true, onFinish: () => setRetrying(false) })
  }
  const reject = () => {
    if (!l.urls.reject) return
    post(l.urls.reject, { comment }, {
      preserveScroll: true,
      onSuccess: () => setComment(""),
      onFinish: () => setRejecting(false),
    })
  }

  return (
    <Stack>
      <PageHeader
        title={t("lifecycle.title")}
        description={t("lifecycle.intro")}
        actions={
          <Badge size="lg" color={STUDY_STATUS_COLORS[l.status]} variant="light" miw="max-content" data-testid="lifecycle-state">
            {t(`lifecycle.states.${l.status}`)}
          </Badge>
        }
      />
      {errors.lifecycle && (
        <Alert color="red" variant="light" data-testid="lifecycle-error">
          {errors.lifecycle}
        </Alert>
      )}

      <Card withBorder maw={960}>
        <InfoTable
          rows={[
            { label: t("lifecycle.status"), value: t(`lifecycle.states.${l.status}`) },
            ...(l.closed_at ? [{ label: t("lifecycle.closed_at"), value: l.closed_at }] : []),
            { label: t("lifecycle.retention"), value: t("lifecycle.retention_years", { n: l.retention_years }) },
            {
              label: t("lifecycle.retain_until"),
              value: l.retain_until ?? t("lifecycle.retain_until_preview", { date: l.retain_until_preview }),
            },
          ]}
        />
      </Card>

      {l.status === "active" && (
        <Card withBorder maw={960} data-testid="lifecycle-preconditions">
          <Stack gap="xs">
            <Title order={3} size="h4">
              {t("lifecycle.preconditions.title")}
            </Title>
            <Text size="sm" c="dimmed">
              {t("lifecycle.preconditions.hint")}
            </Text>
            <Table verticalSpacing={4}>
              <Table.Tbody>
                {l.preconditions.map((p) => (
                  <Table.Tr key={p.name} data-testid={`precondition-${p.name}`} data-ok={p.ok ? "true" : "false"}>
                    <Table.Td w={32}>
                      {p.ok ? <IconCircleCheck size={18} color="var(--mantine-color-teal-6)" /> : <IconCircleX size={18} color="var(--mantine-color-red-6)" />}
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm" c={p.ok ? undefined : "red.8"}>
                        {t(`lifecycle.preconditions.names.${p.name}`)}
                        {!p.ok && p.count !== null && p.count > 0 ? t("lifecycle.preconditions.count", { n: p.count }) : ""}
                      </Text>
                    </Table.Td>
                    <Table.Td w={220} ta="right">
                      {!p.ok && p.name === "study_locked" && l.urls.locks && (
                        <Anchor component={Link} href={l.urls.locks} size="sm">
                          {t("lifecycle.preconditions.go_locks")}
                        </Anchor>
                      )}
                      {!p.ok && p.name === "no_open_query" && l.urls.queries && (
                        <Anchor component={Link} href={l.urls.queries} size="sm">
                          {t("lifecycle.preconditions.go_queries")}
                        </Anchor>
                      )}
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
            {l.preconditions.every((p) => p.ok) && (
              <Text size="sm" c="teal.8" data-testid="lifecycle-preconditions-ok">
                {t("lifecycle.preconditions.all_ok")}
              </Text>
            )}
          </Stack>
        </Card>
      )}

      {current && (
        <Card withBorder maw={960} data-testid="lifecycle-current">
          <Stack gap="sm">
            <Title order={3} size="h4">
              {t("lifecycle.current")}
            </Title>
            <EntryTable e={current} />
            {l.preconditions_changed && (
              <Alert color="red" variant="light" data-testid="lifecycle-preconditions-changed">
                {t("lifecycle.preconditions_changed")}
              </Alert>
            )}
            {(l.can_decide || l.can_reject) && (
              <Stack gap="xs" data-testid="lifecycle-decide-form">
                <Textarea
                  label={t("lifecycle.decide_comment")}
                  value={comment}
                  onChange={(e) => setComment(e.currentTarget.value)}
                  autosize
                  minRows={2}
                  maxLength={1000}
                  data-testid="lifecycle-comment"
                />
                <Group justify="flex-end">
                  {l.can_reject && (
                    <Button
                      variant="light"
                      color="red"
                      leftSection={<IconX size={16} />}
                      disabled={comment.trim().length < REASON_MIN}
                      onClick={() => setRejecting(true)}
                      data-testid="lifecycle-reject"
                    >
                      {t("lifecycle.reject")}
                    </Button>
                  )}
                  {l.can_decide && (
                    <Button color="indigo" leftSection={<IconSignature size={16} />} onClick={() => setSigning(true)} data-testid="lifecycle-approve">
                      {t("lifecycle.approve")}
                    </Button>
                  )}
                </Group>
              </Stack>
            )}
            {!l.can_decide && !l.can_reject && (
              <Text size="sm" c="dimmed" data-testid="lifecycle-waiting">
                {current.kind === "dispose" || current.kind === "extend"
                  ? t("lifecycle.global_request")
                  : current.own
                    ? t("lifecycle.own_request")
                    : t("lifecycle.waiting")}
              </Text>
            )}
            {l.can_withdraw && l.urls.withdraw && (
              <Group justify="flex-end">
                <PostButton
                  url={l.urls.withdraw}
                  color="gray"
                  confirm={{ title: t("lifecycle.withdraw"), body: t("lifecycle.withdraw_confirm"), ok: t("lifecycle.withdraw"), cancel: t("common.cancel") }}
                  data-testid="lifecycle-withdraw"
                >
                  {t("lifecycle.withdraw")}
                </PostButton>
              </Group>
            )}
          </Stack>
        </Card>
      )}

      {kinds.length > 0 && (
        <Card withBorder maw={960} data-testid="lifecycle-request-form">
          <Stack gap="xs">
            <Title order={3} size="h4">
              {reqKind ? t(`lifecycle.request.${reqKind}_title`) : t("lifecycle.request.choose_title")}
            </Title>
            {kinds.length > 1 ? (
              <Radio.Group
                label={t("lifecycle.request.kind_label")}
                value={reqKind ?? ""}
                onChange={(v) => setChosen(v as RequestKind)}
                withAsterisk
                data-testid="lifecycle-kinds"
              >
                <Stack gap="xs" mt={4}>
                  {kinds.map((k) => (
                    <Radio
                      key={k}
                      value={k}
                      label={t(`lifecycle.kinds.${k}`)}
                      description={k === "close" ? undefined : t(`lifecycle.request.${k}_hint`)}
                      data-testid={`lifecycle-kind-${k}`}
                    />
                  ))}
                </Stack>
              </Radio.Group>
            ) : (
              reqKind !== "close" && (
                <Text size="sm" c="dimmed" data-testid="lifecycle-request-hint">
                  {t(`lifecycle.request.${reqKind}_hint`)}
                </Text>
              )
            )}
            <Textarea
              label={t("lifecycle.request.reason")}
              placeholder={reqKind ? t(`lifecycle.request.reason_placeholder_${reqKind}`) : undefined}
              value={reason}
              onChange={(e) => setReason(e.currentTarget.value)}
              autosize
              minRows={2}
              maxLength={1000}
              withAsterisk
              data-testid="lifecycle-reason"
            />
            <Group justify="flex-end">
              <Button
                color={reqKind ? REQUEST_COLORS[reqKind] : "gray"}
                leftSection={<IconSend size={16} />}
                disabled={!reqKind || reason.trim().length < REASON_MIN}
                onClick={() => setRequesting(true)}
                data-testid="lifecycle-request"
              >
                {reqKind ? t(`lifecycle.request.${reqKind}`) : t("lifecycle.request.choose_title")}
              </Button>
            </Group>
          </Stack>
        </Card>
      )}

      <Card withBorder maw={960} data-testid="lifecycle-archive">
        <Stack gap="xs">
          <Title order={3} size="h4">
            {t("lifecycle.archive.title")}
          </Title>
          {l.archive ? (
            <>
              <InfoTable
                rows={[
                  { label: t("lifecycle.archive.number"), value: <code>{l.archive.number}</code> },
                  {
                    label: t("lifecycle.status"),
                    value: (
                      <Badge variant="light" color={ARCHIVE_COLORS[l.archive.status] ?? "gray"} data-testid="lifecycle-archive-status">
                        {t(`lifecycle.archive.statuses.${l.archive.status}`)}
                      </Badge>
                    ),
                  },
                  { label: t("lifecycle.archive.requested_at"), value: l.archive.requested_at },
                  ...archiveRows(l.archive, t),
                  ...(l.archive.error
                    ? [{ label: t("lifecycle.archive.error"), value: <span data-testid="lifecycle-archive-error">{l.archive.error}</span> }]
                    : []),
                ]}
              />
              {building && (
                <Text size="sm" c="dimmed" data-testid="lifecycle-archive-building">
                  {t(l.archive.status === "requested" ? "lifecycle.archive.pending_worker" : "lifecycle.archive.pending_verify")}
                </Text>
              )}
              {l.archive.purge_readiness && <PurgePanel a={l.archive} />}
              {l.archive.retry_url && (
                <Group justify="space-between" align="center">
                  <Text size="sm" c="dimmed">
                    {t("lifecycle.archive.retry_hint")}
                  </Text>
                  <Button
                    variant="light"
                    leftSection={<IconRefresh size={16} />}
                    onClick={() => setRetrying(true)}
                    data-testid="lifecycle-archive-retry"
                  >
                    {t("lifecycle.archive.retry")}
                  </Button>
                </Group>
              )}
            </>
          ) : (
            <Text size="sm" c="dimmed">
              {t("lifecycle.archive.none")}
            </Text>
          )}
        </Stack>
      </Card>

      <Card withBorder maw={960}>
        <Stack gap="xs">
          <Title order={3} size="h4">
            {t("lifecycle.history")}
          </Title>
          {l.history.length === 0 ? (
            <Text size="sm" c="dimmed">
              {t("lifecycle.no_history")}
            </Text>
          ) : (
            <Table verticalSpacing={4} data-testid="lifecycle-history">
              <Table.Tbody>
                {l.history.map((h) => (
                  <Table.Tr key={h.id}>
                    <Table.Td w={110}>
                      <Badge size="sm" variant="light" color={STATUS_COLORS[h.status]}>
                        {t(`lifecycle.statuses.${h.status}`)}
                      </Badge>
                    </Table.Td>
                    <Table.Td w={90}>
                      <Text size="sm">{t(`lifecycle.kinds.${h.kind}`)}</Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">
                        {h.requested_by}
                        {t("common.paren", { text: h.requested_at })}: {h.reason}
                      </Text>
                      {h.decided_by && h.status !== "withdrawn" && (
                        <Text size="xs" c="dimmed">
                          {h.decided_by}
                          {t("common.paren", { text: h.decided_at })}
                          {h.comment ? `: ${h.comment}` : ""}
                        </Text>
                      )}
                      {h.signature && (
                        <Text size="xs" c="dimmed">
                          {t("lifecycle.signature")}: {h.signature.signer}
                          {t("common.paren", { text: h.signature.at })}
                        </Text>
                      )}
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          )}
        </Stack>
      </Card>

      <SignDialog
        opened={signing}
        onClose={() => setSigning(false)}
        url={l.urls.approve ?? ""}
        targets={[{ id: 1, label: target }]}
        meaning={t(`lifecycle.meanings.${kind}`)}
        signerName={l.sign.signer_name}
        firstReauth={l.sign.first_reauth}
        extra={{ comment }}
        title={t(`lifecycle.sign_title_${kind}`)}
        submitLabel={t("lifecycle.approve")}
        notes={
          <Stack gap={4}>
            {current && (
              <Text size="sm" data-testid="lifecycle-sign-text">
                {`${t("lifecycle.reason")}: ${current.reason}`}
              </Text>
            )}
            {kind === "finalize" && l.archive && (
              <Stack gap={0} data-testid="lifecycle-sign-finalize">
                <Text size="sm">{t("lifecycle.sign_finalize.snapshot_at", { v: l.archive.snapshot_at ?? "" })}</Text>
                <Text size="sm" style={{ wordBreak: "break-all" }}>
                  {t("lifecycle.sign_finalize.manifest", { v: l.archive.manifest_sha256 ?? "" })}
                </Text>
                <Text size="sm" style={{ wordBreak: "break-all" }}>
                  {t("lifecycle.sign_finalize.tables", { v: l.archive.tables_sha256 ?? "" })}
                </Text>
                <Text size="sm">{t("lifecycle.sign_finalize.retain_until", { v: l.archive.retain_until ?? "" })}</Text>
              </Stack>
            )}
            {comment.trim() && <Text size="sm">{`${t("lifecycle.comment")}: ${comment}`}</Text>}
            <Text size="sm" c="orange.8">
              {t(`lifecycle.warning_${kind}`)}
            </Text>
          </Stack>
        }
        onSigned={() => setComment("")}
      />

      <ConfirmModal
        opened={requesting}
        onClose={() => setRequesting(false)}
        title={reqKind ? t(`lifecycle.request.${reqKind}_title`) : ""}
        okLabel={reqKind ? t(`lifecycle.request.${reqKind}`) : ""}
        loading={busy}
        onOk={submitRequest}
        okTestId="lifecycle-request-submit"
      >
        <Text size="sm">{`${t("lifecycle.request.reason")}: ${reason}`}</Text>
      </ConfirmModal>

      <ConfirmModal
        opened={rejecting}
        onClose={() => setRejecting(false)}
        title={t("lifecycle.reject_title")}
        okLabel={t("lifecycle.reject")}
        okColor="red"
        loading={busy}
        onOk={reject}
        okTestId="lifecycle-reject-submit"
      >
        {current && <Text size="sm">{`${t("lifecycle.reason")}: ${current.reason}`}</Text>}
        <Text size="sm">{`${t("lifecycle.reject_reason")}: ${comment}`}</Text>
      </ConfirmModal>

      <ConfirmModal
        opened={retrying}
        onClose={() => setRetrying(false)}
        title={t("lifecycle.archive.retry_title")}
        okLabel={t("lifecycle.archive.retry")}
        loading={busy}
        onOk={retryArchive}
        okTestId="lifecycle-archive-retry-submit"
      >
        <Text size="sm">{t("lifecycle.archive.retry_confirm")}</Text>
      </ConfirmModal>
    </Stack>
  )
}

// 作成の後の値（抽出時点・各段の日時・ファイル数・行数・置き場所・manifest の SHA-256・検証の結果）。ないものは出さない
function archiveRows(a: ArchiveInfo, t: Translate) {
  const rows: { label: string; value: ReactNode }[] = []
  const add = (key: string, value: ReactNode) => {
    if (value !== null && value !== undefined) rows.push({ label: t(`lifecycle.archive.${key}`), value })
  }
  add("snapshot_at", a.snapshot_at)
  add("built_at", a.built_at)
  add("unblinded_at", a.unblinded_at)
  add("verified_at", a.verified_at)
  add("contents", a.files === null ? null : t("lifecycle.archive.contents_value", { files: a.files, rows: (a.rows ?? 0).toLocaleString() }))
  add("location", a.location && <code>{a.location}</code>)
  add("manifest_sha256", a.manifest_sha256 && <code style={{ wordBreak: "break-all" }}>{a.manifest_sha256}</code>)
  add("tables_sha256", a.tables_sha256 && <code style={{ wordBreak: "break-all" }}>{a.tables_sha256}</code>)
  add(
    "verification",
    a.verification &&
      t("lifecycle.archive.verification_value", { tool: a.verification.tool, files: a.verification.files, tables: a.verification.tables }),
  )
  add("finalized_at", a.finalized_at)
  return rows
}

// 確定の後: DB からの削除の前提（4 つ）と、管理タスクによる削除の進み具合（DS-13 9 章。16-4）
function PurgePanel({ a }: { a: ArchiveInfo }) {
  const t = useT()
  const ready = a.purge_readiness ?? []
  const p = a.purge
  const progress: { label: string; value: ReactNode }[] = []
  if (p?.started_at) {
    progress.push({ label: t("lifecycle.archive.purge.started_at"), value: p.started_at })
    progress.push({
      label: t("lifecycle.archive.purge.detached"),
      value: t("lifecycle.archive.purge.detached_value", { n: p.detached, total: p.tables }),
    })
  }
  if (p?.verified_at) progress.push({ label: t("lifecycle.archive.purge.verified_at"), value: p.verified_at })
  if (p?.finished_at) {
    progress.push({ label: t("lifecycle.archive.purge.finished_at"), value: p.finished_at })
    progress.push({
      label: t("lifecycle.archive.purge.deleted"),
      value: t("lifecycle.archive.purge.deleted_value", { n: (p.deleted ?? 0).toLocaleString() }),
    })
  }
  const allOk = ready.every((r) => r.ok)
  const note =
    a.status === "purged"
      ? t("lifecycle.archive.purge.purged")
      : a.status === "purging"
        ? t("lifecycle.archive.purge.purging")
        : allOk
          ? t("lifecycle.archive.readiness.all_ok")
          : t("lifecycle.archive.readiness.not_yet")
  return (
    <Stack gap="xs" mt="xs" data-testid="lifecycle-purge">
      <Title order={4} size="h5">
        {t("lifecycle.archive.readiness.title")}
      </Title>
      <Table verticalSpacing={4}>
        <Table.Tbody>
          {ready.map((r) => (
            <Table.Tr key={r.name} data-testid={`purge-ready-${r.name}`} data-ok={r.ok ? "true" : "false"}>
              <Table.Td w={32}>
                {r.ok ? <IconCircleCheck size={18} color="var(--mantine-color-teal-6)" /> : <IconCircleX size={18} color="var(--mantine-color-gray-5)" />}
              </Table.Td>
              <Table.Td>
                <Text size="sm">{t(`lifecycle.archive.readiness.names.${r.name}`)}</Text>
              </Table.Td>
              <Table.Td w={300}>
                <Text size="sm" c="dimmed">
                  {r.ok
                    ? t(`lifecycle.archive.readiness.done.${r.name}`, { at: r.at ?? "", value: r.value ?? "" })
                    : t(`lifecycle.archive.readiness.waiting.${r.name}`)}
                </Text>
              </Table.Td>
            </Table.Tr>
          ))}
        </Table.Tbody>
      </Table>
      {progress.length > 0 && <InfoTable rows={progress} />}
      <Text size="sm" c={a.status === "finalized" && allOk ? "teal.8" : "dimmed"} data-testid="lifecycle-purge-note">
        {note}
      </Text>
    </Stack>
  )
}

function EntryTable({ e }: { e: LifecycleEntry }) {
  const t = useT()
  return (
    <Table verticalSpacing={4} withTableBorder data-testid="lifecycle-current-entry">
      <Table.Tbody>
        <Table.Tr>
          <Table.Th w={140}>{t("lifecycle.requested_by")}</Table.Th>
          <Table.Td>
            <Group gap={6}>
              <Badge size="sm" variant="light" color="orange">
                {t(`lifecycle.kinds.${e.kind}`)}
              </Badge>
              <Text size="sm">
                {e.requested_by}
                {t("common.paren", { text: e.requested_at })}
              </Text>
            </Group>
            <Text size="sm" c="dimmed">
              {`${t("lifecycle.reason")}: ${e.reason}`}
            </Text>
          </Table.Td>
        </Table.Tr>
      </Table.Tbody>
    </Table>
  )
}
