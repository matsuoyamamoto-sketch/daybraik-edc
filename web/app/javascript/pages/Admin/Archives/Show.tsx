// 全体のアーカイブの詳細（DS-13 6.4・10・11 章。段階 16 の 16-5。2026-12-18 のユーザーの選択「共通のサイドバーに一覧と詳細」
// 「ファイルごと」「承認の後にワーカーが自動で」）。試験とアーカイブの状態・満了日・保持期限・満了前の通知、ファイルごとのダウンロード
// （非盲検のファイルには印）、保存期間の延長（新しい満了日）と廃棄の申請（アーカイブの管理）→ 別の人の承認（電子署名）か却下
// （アーカイブの承認）、申請した本人の取り下げ、申請の履歴。廃棄の承認の後（保持期限の後）と延長の承認の後は 5 秒ごとに読み直す
import { Link, router } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Group, Radio, Stack, Table, Text, Textarea, Title } from "@mantine/core"
import { DateInput } from "@mantine/dates"
import { IconArrowLeft, IconDownload, IconSend, IconSignature, IconX } from "@tabler/icons-react"
import { useEffect, useState } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import InfoTable, { type InfoRow } from "@/components/InfoTable"
import PageHeader from "@/components/PageHeader"
import PostButton from "@/components/PostButton"
import SignDialog from "@/components/review/SignDialog"
import { usePageErrors } from "@/hooks/usePageErrors"
import { useSending } from "@/hooks/useSending"
import { ARCHIVE_COLORS } from "@/lib/archiveColors"
import { useT, type Translate } from "@/lib/i18n"
import type { ArchiveDetail, ArchiveEntry, ArchiveFile, ArchiveKind } from "@/types/archives"
import type { LifecycleStatus } from "@/types/lifecycle"

const STATUS_COLORS: Record<LifecycleStatus, string> = { pending: "orange", approved: "teal", rejected: "red", withdrawn: "gray" }
const KIND_COLORS: Record<ArchiveKind, string> = { extend: "indigo", dispose: "red" }
const REASON_MIN = 5
const POLL_MS = 5000

type Props = { detail: ArchiveDetail }

export default function ArchivesShow({ detail: d }: Props) {
  const t = useT()
  const errors = usePageErrors()
  const [chosen, setChosen] = useState<ArchiveKind | null>(null)
  const [reason, setReason] = useState("")
  const [date, setDate] = useState<string | null>(null)
  const [comment, setComment] = useState("")
  const [requesting, setRequesting] = useState(false)
  const [rejecting, setRejecting] = useState(false)
  const [signing, setSigning] = useState(false)
  const { sending: busy, post } = useSending()
  const a = d.archive
  const kinds = d.can_request
  // 申請できる種類が 1 つならそれ、2 つ（延長と廃棄）なら選んだもの
  const reqKind = kinds.length === 1 ? kinds[0] : chosen && kinds.includes(chosen) ? chosen : null
  const current = d.current
  const ours = current && (current.kind === "extend" || current.kind === "dispose") ? current : null
  const signKind: ArchiveKind = ours?.kind === "extend" ? "extend" : "dispose"

  useEffect(() => {
    if (!d.polling) return
    const id = window.setInterval(() => {
      if (!document.hidden) router.reload({ only: ["detail"] })
    }, POLL_MS)
    return () => window.clearInterval(id)
  }, [d.polling])

  const submitRequest = () => {
    if (!reqKind) return
    post(d.urls.request, { kind: reqKind, reason, ...(reqKind === "extend" ? { retain_until: date ?? "" } : {}) }, {
      preserveScroll: true,
      onSuccess: () => {
        setReason("")
        setDate(null)
        setChosen(null)
      },
      onFinish: () => setRequesting(false),
    })
  }
  const reject = () => {
    if (!d.urls.reject) return
    post(d.urls.reject, { comment }, {
      preserveScroll: true,
      onSuccess: () => setComment(""),
      onFinish: () => setRejecting(false),
    })
  }
  const target =
    signKind === "extend"
      ? t("archives.sign_target_extend", { study: d.study.oid, archive: a.number, from: ours?.retain_from ?? "", to: ours?.retain_to ?? "" })
      : t("archives.sign_target_dispose", { study: d.study.oid, archive: a.number, date: ours?.retain_from ?? "" })
  const requestReady = reqKind !== null && reason.trim().length >= REASON_MIN && (reqKind !== "extend" || !!date)

  return (
    <Stack>
      <PageHeader
        title={`${t("archives.title")}: ${d.study.oid}`}
        description={d.study.name}
        actions={
          <Badge size="lg" color={ARCHIVE_COLORS[a.status] ?? "gray"} variant="light" miw="max-content" data-testid="archive-status">
            {t(`lifecycle.archive.statuses.${a.status}`)}
          </Badge>
        }
      />
      <Anchor component={Link} href={d.urls.list} size="sm">
        <Group gap={4}>
          <IconArrowLeft size={14} />
          {t("archives.back")}
        </Group>
      </Anchor>
      {errors.archive && (
        <Alert color="red" variant="light" data-testid="archive-error">
          {errors.archive}
        </Alert>
      )}

      <Card withBorder maw={960}>
        <InfoTable rows={infoRows(d, t)} />
        {a.status === "disposing" && (
          <Text size="sm" c="orange.8" mt="xs" data-testid="archive-disposing">
            {d.polling ? t("archives.disposing_now") : t("archives.disposing_wait", { date: lockDate(d) })}
          </Text>
        )}
        {a.status === "disposed" && (
          <Text size="sm" c="dimmed" mt="xs" data-testid="archive-disposed">
            {t("archives.disposed_note")}
          </Text>
        )}
        {d.polling && a.status !== "disposing" && (
          <Text size="sm" c="dimmed" mt="xs" data-testid="archive-lock-pending">
            {t("archives.object_lock_pending")}
          </Text>
        )}
      </Card>

      {current && (
        <Card withBorder maw={960} data-testid="archive-current">
          <Stack gap="sm">
            <Title order={3} size="h4">
              {t("archives.current")}
            </Title>
            <EntryBlock e={current} />
            {!ours && (
              <Text size="sm" c="dimmed" data-testid="archive-other-pending">
                {t("archives.other_pending", { kind: t(`lifecycle.kinds.${current.kind}`) })}
              </Text>
            )}
            {(d.can_decide || d.can_reject) && (
              <Stack gap="xs" data-testid="archive-decide-form">
                <Textarea
                  label={t("lifecycle.decide_comment")}
                  value={comment}
                  onChange={(e) => setComment(e.currentTarget.value)}
                  autosize
                  minRows={2}
                  maxLength={1000}
                  data-testid="archive-comment"
                />
                <Group justify="flex-end">
                  {d.can_reject && (
                    <Button
                      variant="light"
                      color="red"
                      leftSection={<IconX size={16} />}
                      disabled={comment.trim().length < REASON_MIN}
                      onClick={() => setRejecting(true)}
                      data-testid="archive-reject"
                    >
                      {t("lifecycle.reject")}
                    </Button>
                  )}
                  {d.can_decide && (
                    <Button color="indigo" leftSection={<IconSignature size={16} />} onClick={() => setSigning(true)} data-testid="archive-approve">
                      {t("lifecycle.approve")}
                    </Button>
                  )}
                </Group>
              </Stack>
            )}
            {ours && !d.can_decide && !d.can_reject && (
              <Text size="sm" c="dimmed" data-testid="archive-waiting">
                {current.own ? t("lifecycle.own_request") : t("lifecycle.waiting")}
              </Text>
            )}
            {d.can_withdraw && d.urls.withdraw && (
              <Group justify="flex-end">
                <PostButton
                  url={d.urls.withdraw}
                  color="gray"
                  confirm={{ title: t("lifecycle.withdraw"), body: t("lifecycle.withdraw_confirm"), ok: t("lifecycle.withdraw"), cancel: t("common.cancel") }}
                  data-testid="archive-withdraw"
                >
                  {t("lifecycle.withdraw")}
                </PostButton>
              </Group>
            )}
          </Stack>
        </Card>
      )}

      {kinds.length > 0 && (
        <Card withBorder maw={960} data-testid="archive-request-form">
          <Stack gap="xs">
            <Title order={3} size="h4">
              {reqKind ? t(`archives.request.${reqKind}_title`) : t("archives.request.choose_title")}
            </Title>
            {kinds.length > 1 ? (
              <Radio.Group
                label={t("archives.request.kind_label")}
                value={reqKind ?? ""}
                onChange={(v) => setChosen(v as ArchiveKind)}
                withAsterisk
                data-testid="archive-kinds"
              >
                <Stack gap="xs" mt={4}>
                  {kinds.map((k) => (
                    <Radio
                      key={k}
                      value={k}
                      label={t(`lifecycle.kinds.${k}`)}
                      description={t(`archives.request.${k}_hint`)}
                      data-testid={`archive-kind-${k}`}
                    />
                  ))}
                </Stack>
              </Radio.Group>
            ) : (
              reqKind && (
                <Text size="sm" c="dimmed" data-testid="archive-request-hint">
                  {t(`archives.request.${reqKind}_hint`)}
                </Text>
              )
            )}
            {reqKind === "extend" && d.extend_limits && (
              <DateInput
                label={t("archives.request.retain_until")}
                description={t("archives.request.retain_until_hint", { min: d.extend_limits.min, max: d.extend_limits.max })}
                value={date}
                onChange={setDate}
                minDate={d.extend_limits.min}
                maxDate={d.extend_limits.max}
                valueFormat="YYYY-MM-DD"
                withAsterisk
                clearable
                w={260}
                data-testid="archive-retain-until"
              />
            )}
            <Textarea
              label={t("archives.request.reason")}
              placeholder={reqKind ? t(`archives.request.reason_placeholder_${reqKind}`) : undefined}
              value={reason}
              onChange={(e) => setReason(e.currentTarget.value)}
              autosize
              minRows={2}
              maxLength={1000}
              withAsterisk
              data-testid="archive-reason"
            />
            <Group justify="flex-end">
              <Button
                color={reqKind ? KIND_COLORS[reqKind] : "gray"}
                leftSection={<IconSend size={16} />}
                disabled={!requestReady}
                onClick={() => setRequesting(true)}
                data-testid="archive-request"
              >
                {reqKind ? t(`archives.request.${reqKind}`) : t("archives.request.choose_title")}
              </Button>
            </Group>
          </Stack>
        </Card>
      )}

      <FilesCard d={d} />

      <Card withBorder maw={960}>
        <Stack gap="xs">
          <Title order={3} size="h4">
            {t("lifecycle.history")}
          </Title>
          {d.history.length === 0 ? (
            <Text size="sm" c="dimmed">
              {t("lifecycle.no_history")}
            </Text>
          ) : (
            <Table verticalSpacing={4} data-testid="archive-history">
              <Table.Tbody>
                {d.history.map((h) => (
                  <Table.Tr key={h.id}>
                    <Table.Td w={110}>
                      <Badge size="sm" variant="light" color={STATUS_COLORS[h.status]}>
                        {t(`lifecycle.statuses.${h.status}`)}
                      </Badge>
                    </Table.Td>
                    <Table.Td w={130}>
                      <Text size="sm">{t(`lifecycle.kinds.${h.kind}`)}</Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">
                        {h.requested_by}
                        {t("common.paren", { text: h.requested_at })}: {h.reason}
                      </Text>
                      {h.kind === "extend" && h.retain_to && (
                        <Text size="xs" c="dimmed">
                          {t("archives.retain_change", { from: h.retain_from ?? "", to: h.retain_to })}
                        </Text>
                      )}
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
        url={d.urls.approve ?? ""}
        targets={[{ id: 1, label: target }]}
        meaning={t(`lifecycle.meanings.${signKind}`)}
        signerName={d.sign.signer_name}
        firstReauth={d.sign.first_reauth}
        extra={{ comment }}
        title={t(`archives.sign_title_${signKind}`)}
        submitLabel={t("lifecycle.approve")}
        notes={
          <Stack gap={4}>
            {ours && (
              <Text size="sm" data-testid="archive-sign-text">
                {`${t("lifecycle.reason")}: ${ours.reason}`}
              </Text>
            )}
            {a.manifest_sha256 && (
              <Text size="sm" style={{ wordBreak: "break-all" }}>
                {`${t("archives.manifest_sha256")}: ${a.manifest_sha256}`}
              </Text>
            )}
            {comment.trim() && <Text size="sm">{`${t("lifecycle.comment")}: ${comment}`}</Text>}
            <Text size="sm" c="orange.8">
              {t(`archives.warning_${signKind}`)}
            </Text>
          </Stack>
        }
        onSigned={() => setComment("")}
      />

      <ConfirmModal
        opened={requesting}
        onClose={() => setRequesting(false)}
        title={reqKind ? t(`archives.request.${reqKind}_title`) : ""}
        okLabel={reqKind ? t(`archives.request.${reqKind}`) : ""}
        okColor={reqKind === "dispose" ? "red" : undefined}
        loading={busy}
        onOk={submitRequest}
        okTestId="archive-request-submit"
      >
        {reqKind === "extend" && <Text size="sm">{t("archives.retain_change", { from: a.retain_until ?? "", to: date ?? "" })}</Text>}
        <Text size="sm">{`${t("archives.request.reason")}: ${reason}`}</Text>
      </ConfirmModal>

      <ConfirmModal
        opened={rejecting}
        onClose={() => setRejecting(false)}
        title={t("lifecycle.reject_title")}
        okLabel={t("lifecycle.reject")}
        okColor="red"
        loading={busy}
        onOk={reject}
        okTestId="archive-reject-submit"
      >
        {current && <Text size="sm">{`${t("lifecycle.reason")}: ${current.reason}`}</Text>}
        <Text size="sm">{`${t("lifecycle.reject_reason")}: ${comment}`}</Text>
      </ConfirmModal>
    </Stack>
  )
}

// 保持期限（満了日と記録した保持期限の遅いほう。廃棄のワーカーが待つ日）
function lockDate(d: ArchiveDetail) {
  const dates = [d.archive.retain_until, d.archive.object_lock_until].filter((x): x is string => !!x).sort()
  return dates[dates.length - 1] ?? ""
}

// 試験とアーカイブの値（ないものは出さない）
function infoRows(d: ArchiveDetail, t: Translate): InfoRow[] {
  const a = d.archive
  const rows: InfoRow[] = [
    { label: t("archives.study"), value: `${d.study.oid}${t("common.paren", { text: t(`lifecycle.states.${d.study.status}`) })}` },
    { label: t("archives.number"), value: <code>{a.number}</code> },
  ]
  const add = (key: string, value: string | null | undefined | false) => {
    if (value) rows.push({ label: t(`archives.${key}`), value })
  }
  add("closed_at", d.study.closed_at)
  add("retention", t("lifecycle.retention_years", { n: d.study.retention_years }))
  if (a.retain_until) rows.push({ label: t("archives.retain_until"), value: <span data-testid="archive-retain-until-value">{a.retain_until}</span> })
  rows.push({
    label: t("archives.object_lock_until"),
    value: a.object_lock_until ? t("archives.object_lock_value", { date: a.object_lock_until, at: a.object_lock_at ?? "" }) : t("archives.object_lock_none"),
  })
  rows.push({
    label: t("archives.notices"),
    value: t("archives.notices_value", { d180: a.notices.d180 ?? t("archives.notice_none"), d30: a.notices.d30 ?? t("archives.notice_none") }),
  })
  rows.push({ label: t("archives.location"), value: <code>{a.location}</code> })
  if (a.manifest_sha256) rows.push({ label: t("archives.manifest_sha256"), value: <code style={{ wordBreak: "break-all" }}>{a.manifest_sha256}</code> })
  add("requested_at", a.requested_at)
  add("built_at", a.built_at)
  add("verified_at", a.verified_at)
  add("finalized_at", a.finalized_at)
  add("purged_at", a.purged_at)
  add("disposed_at", a.disposed_at)
  if (a.disposal) {
    rows.push({
      label: t("archives.disposal"),
      value: (
        <span data-testid="archive-disposal">
          {t("archives.disposal_value", { objects: a.disposal.objects, audit_objects: a.disposal.audit_objects })}
          {a.disposal.note ? t("common.paren", { text: a.disposal.note }) : ""}
        </span>
      ),
    })
  }
  return rows
}

// ファイルごとのダウンロード（盲検の部分・追補・非盲検の部分。非盲検には印。DS-13 10 章）
function FilesCard({ d }: { d: ArchiveDetail }) {
  const t = useT()
  return (
    <Card withBorder maw={960} data-testid="archive-files">
      <Stack gap="xs">
        <Title order={3} size="h4">
          {t("archives.files.title")}
        </Title>
        {d.files.length > 0 && (
          <Text size="sm" c="dimmed" data-testid="archive-files-hint">
            {t(d.downloadable ? "archives.files.hint" : d.can_manage ? "archives.files.not_downloadable" : "archives.files.no_permission")}
          </Text>
        )}
        {d.files.length === 0 ? (
          <Text size="sm" c="dimmed">
            {t("archives.files.none")}
          </Text>
        ) : (
          <Table.ScrollContainer minWidth={720}>
            <Table verticalSpacing={4} striped>
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>{t("archives.files.name")}</Table.Th>
                  <Table.Th w={110}>{t("archives.files.part")}</Table.Th>
                  <Table.Th w={110} ta="right">
                    {t("archives.files.bytes")}
                  </Table.Th>
                  <Table.Th w={130}>{t("archives.files.sha256")}</Table.Th>
                  <Table.Th w={140} />
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {d.files.map((f) => (
                  <FileRow key={`${f.part}:${f.name}`} f={f} />
                ))}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
        )}
      </Stack>
    </Card>
  )
}

function FileRow({ f }: { f: ArchiveFile }) {
  const t = useT()
  return (
    <Table.Tr data-testid={`archive-file-${f.name}`} data-part={f.part}>
      <Table.Td>
        <Text size="sm" ff="monospace">
          {f.name}
        </Text>
      </Table.Td>
      <Table.Td>
        <Badge size="sm" variant={f.part === "unblinded" ? "filled" : "light"} color={f.part === "unblinded" ? "red" : f.part === "addendum" ? "grape" : "gray"}>
          {t(`archives.files.parts.${f.part}`)}
        </Badge>
      </Table.Td>
      <Table.Td ta="right">
        <Text size="sm">{f.bytes.toLocaleString()}</Text>
      </Table.Td>
      <Table.Td>
        <Text size="xs" ff="monospace" title={f.sha256}>
          {f.sha256.slice(0, 12)}…
        </Text>
      </Table.Td>
      <Table.Td ta="right">
        {f.url && (
          <Button component="a" href={f.url} size="compact-sm" variant="light" leftSection={<IconDownload size={14} />} data-testid={`archive-download-${f.name}`}>
            {t("archives.files.download")}
          </Button>
        )}
      </Table.Td>
    </Table.Tr>
  )
}

function EntryBlock({ e }: { e: ArchiveEntry }) {
  const t = useT()
  return (
    <Table verticalSpacing={4} withTableBorder data-testid="archive-current-entry">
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
            {e.kind === "extend" && e.retain_to && (
              <Text size="sm" data-testid="archive-current-change">
                {t("archives.retain_change", { from: e.retain_from ?? "", to: e.retain_to })}
              </Text>
            )}
            <Text size="sm" c="dimmed">
              {`${t("lifecycle.reason")}: ${e.reason}`}
            </Text>
          </Table.Td>
        </Table.Tr>
      </Table.Tbody>
    </Table>
  )
}
