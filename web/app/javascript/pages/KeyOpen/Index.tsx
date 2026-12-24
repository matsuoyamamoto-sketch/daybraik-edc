// キーオープンの画面（DS-09 決定 21・8.1。2026-12-14・15 のユーザーの決定。2026-12-15 の選択でサイドバーの独立した画面にした）。
// 試験単位のロックの間に、申請（理由・電子署名）→ 別の人の承認（コメント・電子署名。取り消せない）か却下（コメント）。
// 承認の前なら申請した本人が取り下げられる。群は出さない（割付群はデータの出力にだけ入る）
import { Link } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Group, Stack, Table, Text, Textarea } from "@mantine/core"
import { IconLock, IconSignature, IconX } from "@tabler/icons-react"
import { useState } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import PageHeader from "@/components/PageHeader"
import PostButton from "@/components/PostButton"
import SignDialog from "@/components/review/SignDialog"
import { usePageErrors } from "@/hooks/usePageErrors"
import { useSending } from "@/hooks/useSending"
import { useT } from "@/lib/i18n"
import type { KeyOpenEntry, KeyOpenProps, KeyOpenStatus } from "@/types/randomization"

const STATE_COLORS: Record<KeyOpenProps["state"], string> = { not_locked: "gray", ready: "blue", pending: "orange", done: "teal" }
const STATUS_COLORS: Record<KeyOpenStatus, string> = { pending: "orange", approved: "teal", rejected: "red", withdrawn: "gray" }

type Props = { study: { id: number; oid: string }; key_open: KeyOpenProps }

export default function KeyOpenIndex({ study, key_open: k }: Props) {
  const t = useT()
  const errors = usePageErrors()
  const [reason, setReason] = useState("")
  const [comment, setComment] = useState("")
  const [sign, setSign] = useState<"request" | "approve" | null>(null)
  const [rejecting, setRejecting] = useState(false)
  const { sending: busy, post } = useSending()
  const target = t("randomization.key_open.sign_target", { study: study.oid, n: k.allocations })
  const current = k.current

  const reject = () => {
    if (!k.urls.reject) return
    post(k.urls.reject, { comment }, {
      preserveScroll: true,
      onFinish: () => setRejecting(false),
    })
  }

  return (
    <Stack>
      <PageHeader
        title={t("randomization.key_open.title")}
        description={t("randomization.key_open.intro")}
        actions={
          <Badge size="lg" color={STATE_COLORS[k.state]} variant="light" miw="max-content" data-testid="key-open-state">
            {t(`randomization.key_open.states.${k.state}`)}
          </Badge>
        }
      />
      {errors.key_open && (
        <Alert color="red" variant="light" data-testid="key-open-error">
          {errors.key_open}
        </Alert>
      )}
    <Card withBorder data-testid="key-open">
      <Stack gap="sm">
        {k.state === "not_locked" && (
          <Alert color="gray" variant="light" icon={<IconLock size={18} />} data-testid="key-open-not-locked">
            <Stack gap={4}>
              <Text size="sm">{t("randomization.key_open.not_locked")}</Text>
              {k.urls.locks && (
                <Anchor component={Link} href={k.urls.locks} size="sm" data-testid="key-open-go-locks">
                  {t("randomization.key_open.go_locks")}
                </Anchor>
              )}
            </Stack>
          </Alert>
        )}
        {k.allocations === 0 && k.state !== "done" && (
          <Text size="sm" c="dimmed">
            {t("randomization.key_open.no_allocations")}
          </Text>
        )}
        {k.state === "done" && (
          <Alert color="teal" variant="light" data-testid="key-open-done">
            {t("randomization.key_open.done_note")}
          </Alert>
        )}
        {k.lock_released && (
          <Alert color="red" variant="light" data-testid="key-open-lock-released">
            {t("randomization.key_open.lock_released")}
          </Alert>
        )}

        {current && <Entry e={current} />}

        {k.can_request && (
          <Stack gap="xs" data-testid="key-open-request-form">
            <Textarea
              label={t("randomization.key_open.reason")}
              placeholder={t("randomization.key_open.reason_placeholder")}
              value={reason}
              onChange={(e) => setReason(e.currentTarget.value)}
              autosize
              minRows={2}
              maxLength={1000}
              withAsterisk
              data-testid="key-open-reason"
            />
            <Group justify="flex-end">
              <Button color="indigo" leftSection={<IconSignature size={16} />} disabled={reason.trim().length < 2} onClick={() => setSign("request")} data-testid="key-open-request">
                {t("randomization.key_open.request")}
              </Button>
            </Group>
          </Stack>
        )}

        {current?.status === "pending" && (k.can_decide || k.can_reject) && (
          <Stack gap="xs" data-testid="key-open-decide-form">
            <Textarea
              label={t("randomization.key_open.comment")}
              value={comment}
              onChange={(e) => setComment(e.currentTarget.value)}
              autosize
              minRows={2}
              maxLength={1000}
              withAsterisk
              data-testid="key-open-comment"
            />
            <Group justify="flex-end">
              {k.can_reject && (
                <Button variant="light" color="red" leftSection={<IconX size={16} />} disabled={comment.trim().length < 2} onClick={() => setRejecting(true)} data-testid="key-open-reject">
                  {t("randomization.key_open.reject")}
                </Button>
              )}
              {k.can_decide && (
                <Button color="indigo" leftSection={<IconSignature size={16} />} disabled={comment.trim().length < 2} onClick={() => setSign("approve")} data-testid="key-open-approve">
                  {t("randomization.key_open.approve")}
                </Button>
              )}
            </Group>
          </Stack>
        )}

        {current?.status === "pending" && !k.can_decide && !k.can_reject && (
          <Text size="sm" c="dimmed" data-testid="key-open-waiting">
            {current.own ? t("randomization.key_open.own_request") : t("randomization.key_open.waiting")}
          </Text>
        )}
        {k.can_withdraw && k.urls.withdraw && (
          <Group justify="flex-end">
            <PostButton
              url={k.urls.withdraw}
              color="gray"
              confirm={{ title: t("randomization.key_open.withdraw"), body: t("randomization.key_open.withdraw_confirm"), ok: t("randomization.key_open.withdraw"), cancel: t("common.cancel") }}
              data-testid="key-open-withdraw"
            >
              {t("randomization.key_open.withdraw")}
            </PostButton>
          </Group>
        )}

        {k.history.length > 0 && (
          <div>
            <Text size="sm" fw={600} mb={4}>
              {t("randomization.key_open.history")}
            </Text>
            <Table verticalSpacing={4} data-testid="key-open-history">
              <Table.Tbody>
                {k.history.map((h) => (
                  <Table.Tr key={h.id}>
                    <Table.Td w={110}>
                      <Badge size="sm" variant="light" color={STATUS_COLORS[h.status]}>
                        {t(`randomization.key_open.statuses.${h.status}`)}
                      </Badge>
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
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </div>
        )}
      </Stack>

      <SignDialog
        opened={sign !== null}
        onClose={() => setSign(null)}
        url={(sign === "approve" ? k.urls.approve : k.urls.request) ?? ""}
        targets={[{ id: 1, label: target }]}
        meaning={sign === "approve" ? k.sign.meanings.approve : k.sign.meanings.request}
        signerName={k.sign.signer_name}
        firstReauth={k.sign.first_reauth}
        extra={sign === "approve" ? { comment } : { reason }}
        title={sign === "approve" ? t("randomization.key_open.sign_title_approve") : t("randomization.key_open.sign_title_request")}
        submitLabel={sign === "approve" ? t("randomization.key_open.approve") : t("randomization.key_open.request")}
        notes={
          <Stack gap={4}>
            <Text size="sm" data-testid="key-open-sign-text">
              {sign === "approve" ? `${t("randomization.key_open.comment")}: ${comment}` : `${t("randomization.key_open.reason")}: ${reason}`}
            </Text>
            <Text size="sm" c="orange.8">
              {t("randomization.key_open.warning")}
            </Text>
          </Stack>
        }
        onSigned={() => {
          setReason("")
          setComment("")
        }}
      />

      <ConfirmModal
        opened={rejecting}
        onClose={() => setRejecting(false)}
        title={t("randomization.key_open.reject_title")}
        okLabel={t("randomization.key_open.reject")}
        okColor="red"
        loading={busy}
        onOk={reject}
        okTestId="key-open-reject-submit"
      >
        {current && <Text size="sm">{`${t("randomization.key_open.reason")}: ${current.reason}`}</Text>}
        <Text size="sm">{`${t("randomization.key_open.comment")}: ${comment}`}</Text>
      </ConfirmModal>
    </Card>
    </Stack>
  )
}

function Entry({ e }: { e: KeyOpenEntry }) {
  const t = useT()
  return (
    <Table verticalSpacing={4} withTableBorder data-testid="key-open-current">
      <Table.Tbody>
        <Table.Tr>
          <Table.Th w={140}>{t("randomization.key_open.requested_by")}</Table.Th>
          <Table.Td>
            <Text size="sm">
              {e.requested_by}
              {t("common.paren", { text: e.requested_at })}
            </Text>
            <Text size="sm" c="dimmed">
              {`${t("randomization.key_open.reason")}: ${e.reason}`}
            </Text>
          </Table.Td>
        </Table.Tr>
        {e.decided_by && (
          <Table.Tr>
            <Table.Th>{t("randomization.key_open.decided_by")}</Table.Th>
            <Table.Td>
              <Group gap={6}>
                <Badge size="sm" variant="light" color={STATUS_COLORS[e.status]}>
                  {t(`randomization.key_open.statuses.${e.status}`)}
                </Badge>
                <Text size="sm">
                  {e.decided_by}
                  {t("common.paren", { text: e.decided_at })}
                </Text>
              </Group>
              {e.comment && (
                <Text size="sm" c="dimmed">
                  {`${t("randomization.key_open.comment")}: ${e.comment}`}
                </Text>
              )}
            </Table.Td>
          </Table.Tr>
        )}
        {e.signatures.length > 0 && (
          <Table.Tr>
            <Table.Th>{t("randomization.key_open.signatures")}</Table.Th>
            <Table.Td data-testid="key-open-signatures">
              {e.signatures.map((g, i) => (
                <Text size="sm" key={i}>
                  {g.signer}
                  {t("common.paren", { text: g.at })}: {g.meaning}
                </Text>
              ))}
            </Table.Td>
          </Table.Tr>
        )}
      </Table.Tbody>
    </Table>
  )
}
