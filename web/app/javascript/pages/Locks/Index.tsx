// フリーズとロックの画面（DS-10 6 章。ユーザーの決定 2026-12-09）。有効なフリーズ・ロック（フリーズの解除・ロックの解除の申請）、
// 承認待ちの申請の承認・却下（試験全体の form.unlock_approve、申請者と別の人、コメントが必須）、最近の決定。試験全体のメニュー
import { Link } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Group, Stack, Table, Text, Textarea, Title } from "@mantine/core"
import { IconCheck, IconCircleCheck, IconCircleX, IconLock, IconLockOpen, IconSnowflake, IconX } from "@tabler/icons-react"
import { useState } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import { LockBanner, LockMenuButton } from "@/components/review/LockControls"
import { usePageErrors } from "@/hooks/usePageErrors"
import { useSending } from "@/hooks/useSending"
import { useT } from "@/lib/i18n"
import type { DecidedRequest, LockInfo, LockMenuProps } from "@/types/review"

type Props = {
  study: { id: number; oid: string }
  locks: LockInfo[]
  decided: DecidedRequest[]
  can_decide: boolean
  study_menu: LockMenuProps
  key_open_done: boolean
  urls: { decide: string; release: string; request: string }
}

type Action = { kind: "release" | "request"; lock: LockInfo } | { kind: "approve" | "reject"; lock: LockInfo }

export default function LocksIndex({ locks, decided, study_menu, key_open_done, urls }: Props) {
  const t = useT()
  const errors = usePageErrors()
  const [action, setAction] = useState<Action | null>(null)
  const [text, setText] = useState("")
  const { sending: busy, post } = useSending()
  const pending = locks.filter((l) => l.request)

  const open = (a: Action) => {
    setText("")
    setAction(a)
  }
  const submit = () => {
    if (!action) return
    const back = window.location.pathname
    const [url, data] =
      action.kind === "approve" || action.kind === "reject"
        ? [urls.decide, { request_id: action.lock.request?.id, approve: action.kind === "approve", comment: text, back }]
        : [action.kind === "release" ? urls.release : urls.request, { lock_id: action.lock.id, reason: text, back }]
    post(url, data, {
      preserveScroll: true,
      onFinish: () => setAction(null),
    })
  }

  return (
    <>
      <PageHeader title={t("locks.index.title")} description={t("locks.index.intro")} actions={<LockMenuButton menu={study_menu} />} />
      <Stack gap="md">
        <LockBanner menu={study_menu} error={errors.locks} />
        <LockDiff />

        {pending.length > 0 && (
          <Card withBorder data-testid="locks-pending">
            <Title order={3} size="h4" mb="sm">
              {t("locks.index.pending_title", { n: pending.length })}
            </Title>
            <Table verticalSpacing="xs" className="edc-badge-full">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>{t("locks.index.col_target")}</Table.Th>
                  <Table.Th>{t("locks.index.col_requested")}</Table.Th>
                  <Table.Th>{t("locks.index.col_request_reason")}</Table.Th>
                  <Table.Th w={220} />
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {pending.map((l) => (
                  <Table.Tr key={l.id} data-testid={`locks-pending-${l.id}`}>
                    <Table.Td>
                      <Target lock={l} />
                    </Table.Td>
                    <Table.Td className="edc-num">
                      {l.request?.by}
                      <Text size="xs" c="dimmed">
                        {l.request?.at}
                      </Text>
                    </Table.Td>
                    <Table.Td>{l.request?.reason}</Table.Td>
                    <Table.Td>
                      {l.can_decide ? (
                        <Group gap="xs">
                          <Button size="xs" color="teal" leftSection={<IconCheck size={14} />} onClick={() => open({ kind: "approve", lock: l })} data-testid="locks-approve">
                            {t("locks.index.approve")}
                          </Button>
                          <Button size="xs" variant="light" color="red" leftSection={<IconX size={14} />} onClick={() => open({ kind: "reject", lock: l })} data-testid="locks-reject">
                            {t("locks.index.reject")}
                          </Button>
                        </Group>
                      ) : (
                        <Text size="xs" c="dimmed">
                          {l.request?.own ? t("locks.index.own_request") : t("locks.index.waiting")}
                        </Text>
                      )}
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Card>
        )}

        <Card withBorder padding={0}>
          <Title order={3} size="h4" p="sm">
            {t("locks.index.active_title", { n: locks.length })}
          </Title>
          {locks.length === 0 ? (
            <EmptyState>
              {t("locks.index.empty")}
            </EmptyState>
          ) : (
            <Table highlightOnHover verticalSpacing="xs" className="edc-badge-full" data-testid="locks-table">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>{t("locks.index.col_level")}</Table.Th>
                  <Table.Th>{t("locks.index.col_target")}</Table.Th>
                  <Table.Th>{t("locks.index.col_site")}</Table.Th>
                  <Table.Th>{t("locks.index.col_reason")}</Table.Th>
                  <Table.Th>{t("locks.index.col_applied")}</Table.Th>
                  <Table.Th w={200} />
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {locks.map((l) => (
                  <Table.Tr key={l.id} data-testid={`locks-row-${l.id}`}>
                    <Table.Td>
                      <Badge variant="light" color={l.level === "lock" ? "dark" : "blue"} leftSection={l.level === "lock" ? <IconLock size={12} /> : <IconSnowflake size={12} />}>
                        {t(`locks.levels.${l.level}`)}
                      </Badge>
                    </Table.Td>
                    <Table.Td>
                      <Target lock={l} />
                    </Table.Td>
                    <Table.Td>{l.site_code}</Table.Td>
                    <Table.Td>{l.reason}</Table.Td>
                    <Table.Td className="edc-num">
                      {l.by}
                      <Text size="xs" c="dimmed">
                        {l.at}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      {l.can_release && (
                        <Button size="xs" variant="light" leftSection={<IconLockOpen size={14} />} onClick={() => open({ kind: "release", lock: l })} data-testid="locks-release">
                          {t("locks.menu.release")}
                        </Button>
                      )}
                      {l.can_request && (
                        <Button size="xs" variant="light" leftSection={<IconLockOpen size={14} />} onClick={() => open({ kind: "request", lock: l })} data-testid="locks-request">
                          {t("locks.menu.request")}
                        </Button>
                      )}
                      {l.request && (
                        <Badge variant="light" color="orange">
                          {t("locks.index.requested")}
                        </Badge>
                      )}
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          )}
        </Card>

        {decided.length > 0 && (
          <Card withBorder padding={0}>
            <Title order={3} size="h4" p="sm">
              {t("locks.index.decided_title")}
            </Title>
            <Table verticalSpacing="xs" className="edc-badge-full" data-testid="locks-decided">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>{t("locks.index.col_decision")}</Table.Th>
                  <Table.Th>{t("locks.index.col_target")}</Table.Th>
                  <Table.Th>{t("locks.index.col_requested")}</Table.Th>
                  <Table.Th>{t("locks.index.col_decided")}</Table.Th>
                  <Table.Th>{t("locks.index.col_comment")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {decided.map((d) => (
                  <Table.Tr key={d.id}>
                    <Table.Td>
                      <Badge variant="light" color={d.decision === "approve" ? "teal" : "red"}>
                        {t(`locks.decisions.${d.decision}`)}
                      </Badge>
                    </Table.Td>
                    <Table.Td>
                      {t(`locks.scopes.${d.scope}`)} {d.subject_no}
                    </Table.Td>
                    <Table.Td>
                      {d.requested_by}
                      <Text size="xs" c="dimmed">
                        {d.request_reason}
                      </Text>
                    </Table.Td>
                    <Table.Td className="edc-num">
                      {d.decided_by}
                      <Text size="xs" c="dimmed">
                        {d.decided_at}
                      </Text>
                    </Table.Td>
                    <Table.Td>{d.comment}</Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Card>
        )}
      </Stack>

      <ConfirmModal
        opened={action !== null}
        onClose={() => setAction(null)}
        title={action ? t(`locks.index.action_${action.kind}`) : ""}
        okLabel={action ? t(`locks.index.action_${action.kind}`) : ""}
        okColor={action?.kind === "reject" ? "red" : "navy"}
        loading={busy}
        disabled={text.trim().length < 2}
        onOk={submit}
        okTestId="locks-submit"
      >
        {action && (
          <Text size="sm">
            {t(`locks.scopes.${action.lock.scope}`)} {action.lock.target}
          </Text>
        )}
        {action?.kind === "request" && action.lock.scope === "study" && key_open_done && (
          <Alert color="orange" variant="light" data-testid="locks-after-key-open">
            {t("randomization.key_open.after_lock_release")}
          </Alert>
        )}
        {(action?.kind === "approve" || action?.kind === "reject") && action.lock.request && (
          <Alert color="gray" variant="light">
            {t("locks.index.request_reason", { reason: action.lock.request.reason })}
          </Alert>
        )}
        <Textarea
          label={action?.kind === "approve" || action?.kind === "reject" ? t("locks.index.comment") : t("locks.menu.reason")}
          value={text}
          onChange={(e) => setText(e.currentTarget.value)}
          autosize
          minRows={2}
          maxLength={1000}
          withAsterisk
          data-testid="locks-text"
        />
      </ConfirmModal>
    </>
  )
}

function Target({ lock }: { lock: LockInfo }) {
  const t = useT()
  return (
    <Group gap={6} wrap="nowrap">
      <Badge variant="outline" color="gray" size="xs">
        {t(`locks.scopes.${lock.scope}`)}
      </Badge>
      {lock.href ? (
        <Anchor component={Link} href={lock.href} size="sm" className="edc-num">
          {lock.target}
        </Anchor>
      ) : (
        <Text size="sm">{lock.target}</Text>
      )}
    </Group>
  )
}

// フリーズとロックの違い（2026-12-14 のユーザーの要望。DS-10 6.1〜6.3 の表を画面の言葉で）
const DIFF_ROWS: { key: string; freeze: boolean; lock: boolean }[] = [
  { key: "data", freeze: false, lock: false },
  { key: "visit", freeze: false, lock: false },
  { key: "query", freeze: true, lock: false },
  { key: "review", freeze: true, lock: false },
  { key: "view", freeze: true, lock: true },
]

function Mark({ ok }: { ok: boolean }) {
  const t = useT()
  return (
    <Group gap={4} wrap="nowrap">
      {ok ? <IconCircleCheck size={16} color="var(--mantine-color-teal-6)" /> : <IconCircleX size={16} color="var(--mantine-color-red-6)" />}
      <Text size="sm">{ok ? t("locks.diff.can") : t("locks.diff.cannot")}</Text>
    </Group>
  )
}

export function LockDiff() {
  const t = useT()
  return (
    <Card withBorder data-testid="locks-diff">
      <Title order={3} size="h4" mb="sm">
        {t("locks.diff.title")}
      </Title>
      <Table verticalSpacing={4} withColumnBorders>
        <Table.Thead>
          <Table.Tr>
            <Table.Th>{t("locks.diff.col_op")}</Table.Th>
            <Table.Th w={260}>
              <Group gap={4} wrap="nowrap">
                <IconSnowflake size={14} />
                {t("locks.levels.freeze")}
              </Group>
            </Table.Th>
            <Table.Th w={260}>
              <Group gap={4} wrap="nowrap">
                <IconLock size={14} />
                {t("locks.levels.lock")}
              </Group>
            </Table.Th>
          </Table.Tr>
        </Table.Thead>
        <Table.Tbody>
          {DIFF_ROWS.map((r) => (
            <Table.Tr key={r.key}>
              <Table.Td>{t(`locks.diff.rows.${r.key}`)}</Table.Td>
              <Table.Td>
                <Mark ok={r.freeze} />
              </Table.Td>
              <Table.Td>
                <Mark ok={r.lock} />
              </Table.Td>
            </Table.Tr>
          ))}
          <Table.Tr>
            <Table.Td>{t("locks.diff.apply")}</Table.Td>
            <Table.Td>{t("locks.diff.apply_freeze")}</Table.Td>
            <Table.Td>{t("locks.diff.apply_lock")}</Table.Td>
          </Table.Tr>
          <Table.Tr>
            <Table.Td>{t("locks.diff.release")}</Table.Td>
            <Table.Td>{t("locks.diff.release_freeze")}</Table.Td>
            <Table.Td>{t("locks.diff.release_lock")}</Table.Td>
          </Table.Tr>
        </Table.Tbody>
      </Table>
      <Text size="xs" c="dimmed" mt="xs">
        {t("locks.diff.note")}
      </Text>
    </Card>
  )
}
