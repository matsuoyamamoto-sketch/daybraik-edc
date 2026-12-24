// 試験の利用者と招待（user.manage。DS-02 9 章）。招待のメールの再送、付与の取り消し（理由が必須。DS-01 5.6）、
// 新しい利用者の招待（本人確認の方法を記録する）。施設を限って user.manage を付与された人（標準では PI）は、その施設の
// 施設単位のロールの付与だけを見て、招待・取り消す（site_limited。2026-12-16）。AI の一括で残った本人確認待ちは一覧の上に出す（2026-12-19）
import { Card, Stack, Table } from "@mantine/core"
import { IconSend } from "@tabler/icons-react"
import InviteForm, { type Option } from "@/components/InviteForm"
import PageHeader from "@/components/PageHeader"
import PendingInvitations, { type PendingRow } from "@/components/PendingInvitations"
import PostButton from "@/components/PostButton"
import ReasonForm from "@/components/ReasonForm"
import { useT } from "@/lib/i18n"

type Member = {
  id: number
  login: string
  name: string
  status: string
  role: string
  site: string
  resend_url: string | null
  revoke_url: string
}
type Props = {
  study: { id: number; oid: string }
  members: Member[]
  pending: PendingRow[]
  site_limited: boolean
  roles: Option[]
  sites: Option[]
  locales: Option[]
  verification_methods: Option[]
  urls: { create: string }
}

export default function StudyMembersIndex({ study, members, pending, site_limited, roles, sites, locales, verification_methods, urls }: Props) {
  const t = useT()
  return (
    <Stack gap="lg">
      <PageHeader title={t("members.title", { oid: study.oid })} description={site_limited ? t("members.site_limited") : undefined} />
      <PendingInvitations rows={pending} locales={locales} verificationMethods={verification_methods} />
      <Card withBorder padding={0}>
        <Table.ScrollContainer minWidth={960}>
          <Table verticalSpacing="sm" horizontalSpacing="md" data-testid="members">
            <Table.Thead>
              <Table.Tr>
                <Table.Th>{t("identity.login_id")}</Table.Th>
                <Table.Th>{t("members.name")}</Table.Th>
                <Table.Th>{t("members.status")}</Table.Th>
                <Table.Th>{t("members.role")}</Table.Th>
                <Table.Th>{t("members.site")}</Table.Th>
                <Table.Th />
                <Table.Th w={300} />
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {members.map((m) => (
                <Table.Tr key={m.id}>
                  <Table.Td>{m.login}</Table.Td>
                  <Table.Td>{m.name}</Table.Td>
                  <Table.Td>{m.status}</Table.Td>
                  <Table.Td>{m.role}</Table.Td>
                  <Table.Td>{m.site}</Table.Td>
                  <Table.Td>
                    {m.resend_url && (
                      <PostButton url={m.resend_url} leftSection={<IconSend size={14} />}>
                        {t("members.resend")}
                      </PostButton>
                    )}
                  </Table.Td>
                  <Table.Td>
                    <ReasonForm url={m.revoke_url} label={t("members.revoke")} placeholder={t("members.revoke_hint")} maxLength={200} color="red" />
                  </Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        </Table.ScrollContainer>
      </Card>

      <InviteForm
        url={urls.create}
        title={t("members.invite_title")}
        intro={t("members.invite_intro")}
        roles={roles}
        sites={sites}
        siteLimited={site_limited}
        locales={locales}
        verificationMethods={verification_methods}
      />
    </Stack>
  )
}
