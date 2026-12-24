// 利用者の管理: 一覧と検索、管理者権限を付けた招待（全体の user.admin。DS-02 3.1。招待は 2026-12-14）
import { Link, router } from "@inertiajs/react"
import { Anchor, Button, Card, Group, Stack, Table, TextInput } from "@mantine/core"
import { IconSearch } from "@tabler/icons-react"
import { useState, type FormEvent } from "react"
import InviteForm, { type Option } from "@/components/InviteForm"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"

type UserRow = {
  id: number
  login: string
  name: string
  status: string
  locked: string | null
  global_roles: string
  last_login_at: string
  url: string
}
type Props = {
  query: string
  users: UserRow[]
  roles: Option[]
  locales: Option[]
  verification_methods: Option[]
  urls: { index: string; invite: string }
}

export default function AdminUsersIndex({ query, users, roles, locales, verification_methods, urls }: Props) {
  const t = useT()
  const [q, setQ] = useState(query)
  const search = (e: FormEvent) => {
    e.preventDefault()
    router.get(urls.index, q ? { q } : {}, { preserveState: true })
  }
  return (
    <Stack gap="md">
      <PageHeader title={t("admin.users.title")} />
      <form onSubmit={search}>
        <Group gap="xs">
          <TextInput
            type="search"
            name="q"
            aria-label={t("admin.users.search")}
            placeholder={t("admin.users.search")}
            value={q}
            onChange={(e) => setQ(e.currentTarget.value)}
            w={320}
          />
          <Button type="submit" variant="default" leftSection={<IconSearch size={16} />}>
            {t("admin.users.search_submit")}
          </Button>
        </Group>
      </form>
      <Card withBorder padding={0}>
        <Table.ScrollContainer minWidth={760}>
          <Table highlightOnHover verticalSpacing="sm" horizontalSpacing="md" data-testid="users">
            <Table.Thead>
              <Table.Tr>
                <Table.Th>{t("identity.login_id")}</Table.Th>
                <Table.Th>{t("members.name")}</Table.Th>
                <Table.Th>{t("members.status")}</Table.Th>
                <Table.Th>{t("admin.users.global_roles")}</Table.Th>
                <Table.Th>{t("admin.users.locked")}</Table.Th>
                <Table.Th>{t("admin.users.last_login")}</Table.Th>
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {users.map((u) => (
                <Table.Tr key={u.id}>
                  <Table.Td>
                    <Anchor component={Link} href={u.url}>
                      {u.login}
                    </Anchor>
                  </Table.Td>
                  <Table.Td>{u.name}</Table.Td>
                  <Table.Td>{u.status}</Table.Td>
                  <Table.Td>{u.global_roles}</Table.Td>
                  <Table.Td>{u.locked ?? ""}</Table.Td>
                  <Table.Td>{u.last_login_at}</Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        </Table.ScrollContainer>
      </Card>
      <InviteForm
        url={urls.invite}
        title={t("admin.users.invite_title")}
        intro={t("admin.users.invite_intro")}
        roles={roles}
        locales={locales}
        verificationMethods={verification_methods}
        reasonRequired
        multipleRoles
      />
    </Stack>
  )
}
