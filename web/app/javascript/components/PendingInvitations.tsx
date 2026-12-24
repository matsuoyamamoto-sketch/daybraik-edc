// 本人確認待ちの招待（DS-02 9.2。2026-12-19 のユーザーの決定）。AI の一括（MCP の user_apply。本番は申請の承認の後）で、
// アカウントのない人をここに残す。試験の利用者の画面の上に、行があるときだけ出す。本人確認を記録して招待する（氏名・英字の氏名・
// 言語は直せる。画面の招待と同じ処理で、招待のメールが送られる）か、理由を入れて取り消す
import { useForm } from "@inertiajs/react"
import { Badge, Button, Card, Group, Select, SimpleGrid, Stack, Table, Text, TextInput, Title } from "@mantine/core"
import { useState } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import type { Option } from "@/components/InviteForm"
import ReasonForm from "@/components/ReasonForm"
import { useT } from "@/lib/i18n"

export type PendingRow = {
  id: number
  label: string
  email: string
  name_ja: string
  role: string
  site: string
  reason: string
  created: string
  change_request: string | null
  invite_url: string
  cancel_url: string
}

type Props = { rows: PendingRow[]; locales: Option[]; verificationMethods: Option[] }

export default function PendingInvitations({ rows, locales, verificationMethods }: Props) {
  const t = useT()
  const [target, setTarget] = useState<PendingRow | null>(null)
  if (rows.length === 0) return null
  return (
    <Card withBorder padding="lg" data-testid="pending-invitations">
      <Stack gap="sm">
        <Group gap="xs">
          <Title order={3} size="h4">
            {t("members.pending.title")}
          </Title>
          <Badge color="orange" variant="light">
            {rows.length}
          </Badge>
        </Group>
        <Text size="sm" c="dimmed">
          {t("members.pending.intro")}
        </Text>
        <Table.ScrollContainer minWidth={960}>
          <Table verticalSpacing="sm" horizontalSpacing="md">
            <Table.Thead>
              <Table.Tr>
                <Table.Th>{t("members.email")}</Table.Th>
                <Table.Th>{t("members.name")}</Table.Th>
                <Table.Th>{t("members.role")}</Table.Th>
                <Table.Th>{t("members.site")}</Table.Th>
                <Table.Th>{t("members.pending.source")}</Table.Th>
                <Table.Th />
                <Table.Th w={300} />
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {rows.map((r) => (
                <Table.Tr key={r.id} data-testid={`pending-${r.id}`}>
                  <Table.Td>{r.email}</Table.Td>
                  <Table.Td>{r.name_ja}</Table.Td>
                  <Table.Td>{r.role}</Table.Td>
                  <Table.Td>{r.site}</Table.Td>
                  <Table.Td>
                    <Text size="sm">{r.reason}</Text>
                    <Text size="xs" c="dimmed">
                      {r.label}
                      {r.change_request && ` / ${r.change_request}`} / {r.created}
                    </Text>
                  </Table.Td>
                  <Table.Td>
                    <Button size="xs" onClick={() => setTarget(r)}>
                      {t("members.pending.invite")}
                    </Button>
                  </Table.Td>
                  <Table.Td>
                    <ReasonForm url={r.cancel_url} label={t("members.pending.cancel")} placeholder={t("members.pending.cancel_hint")} maxLength={200} color="red" />
                  </Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        </Table.ScrollContainer>
      </Stack>
      {target && (
        <InviteModal key={target.id} row={target} locales={locales} verificationMethods={verificationMethods} onClose={() => setTarget(null)} />
      )}
    </Card>
  )
}

// 本人確認を記録して招待する窓（メール・ロール・施設は AI の行のまま。氏名・英字の氏名・言語は直せる）
function InviteModal({ row, locales, verificationMethods, onClose }: { row: PendingRow; locales: Option[]; verificationMethods: Option[]; onClose: () => void }) {
  const t = useT()
  const form = useForm({ name_ja: row.name_ja, name_en: "", locale: "ja", verification_method: "", verification_note: "" })
  const submit = () => form.post(row.invite_url, { preserveScroll: true, onSuccess: onClose })
  return (
    <ConfirmModal
      opened
      onClose={onClose}
      title={t("members.pending.invite_title", { email: row.email })}
      okLabel={t("members.invite_submit")}
      onOk={submit}
      loading={form.processing}
      disabled={!form.data.name_ja.trim() || !form.data.verification_method}
      okTestId="pending-invite-submit"
      size="lg"
    >
      <Text size="sm">
        {row.role} / {row.site}
      </Text>
      <SimpleGrid cols={{ base: 1, sm: 2 }}>
        <TextInput label={t("members.name_ja")} required maxLength={100} value={form.data.name_ja} onChange={(e) => form.setData("name_ja", e.currentTarget.value)} />
        <TextInput label={t("members.name_en")} maxLength={100} value={form.data.name_en} onChange={(e) => form.setData("name_en", e.currentTarget.value)} />
      </SimpleGrid>
      <Select label={t("members.locale")} data={locales} allowDeselect={false} value={form.data.locale} onChange={(v) => form.setData("locale", v ?? "ja")} />
      <Text size="sm" c="dimmed">
        {t("members.verification_hint")}
      </Text>
      <Select
        label={t("members.verification")}
        data={verificationMethods}
        required
        value={form.data.verification_method || null}
        onChange={(v) => form.setData("verification_method", v ?? "")}
        data-testid="pending-verification-method"
      />
      <TextInput
        label={t("members.verification_note")}
        maxLength={200}
        value={form.data.verification_note}
        onChange={(e) => form.setData("verification_note", e.currentTarget.value)}
      />
    </ConfirmModal>
  )
}
