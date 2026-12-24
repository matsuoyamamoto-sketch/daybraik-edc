// 接続中のアプリ（本人の OAuth の認可。DS-02 11.3）。失効させると、そのアプリはもう EDC を使えない
import { Link, usePage } from "@inertiajs/react"
import { Anchor, Card, Stack, Table, Text } from "@mantine/core"
import EmptyState from "@/components/EmptyState"
import McpServerInfo from "@/components/McpServerInfo"
import PageHeader from "@/components/PageHeader"
import PostButton from "@/components/PostButton"
import { useT } from "@/lib/i18n"

type Grant = { id: number; client: string; authorized_at: string; last_used_at: string | null; expires_at: string; scopes: string; revoke_url: string }

export default function ConnectionsIndex({ grants, urls }: { grants: Grant[]; urls: { account: string } }) {
  const t = useT()
  const { mcp_server } = usePage().props
  return (
    <Stack gap="md">
      <PageHeader title={t("connections.title")} description={t("connections.lead")} />
      <McpServerInfo server={mcp_server} t={t} />
      <Card withBorder padding={0}>
        {grants.length === 0 ? (
          <EmptyState>
            {t("connections.none")}
          </EmptyState>
        ) : (
          <Table.ScrollContainer minWidth={820}>
            <Table verticalSpacing="sm" horizontalSpacing="md" data-testid="connections">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>{t("connections.client")}</Table.Th>
                  <Table.Th>{t("connections.authorized_at")}</Table.Th>
                  <Table.Th>{t("connections.last_used_at")}</Table.Th>
                  <Table.Th>{t("connections.expires_at")}</Table.Th>
                  <Table.Th>{t("connections.scopes")}</Table.Th>
                  <Table.Th />
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {grants.map((g) => (
                  <Table.Tr key={g.id}>
                    <Table.Td fw={600}>{g.client}</Table.Td>
                    <Table.Td>{g.authorized_at}</Table.Td>
                    <Table.Td>{g.last_used_at ?? "—"}</Table.Td>
                    <Table.Td>{g.expires_at}</Table.Td>
                    <Table.Td>
                      <Text size="xs" ff="monospace">
                        {g.scopes}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      <PostButton url={g.revoke_url} color="red">
                        {t("connections.revoke")}
                      </PostButton>
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
        )}
      </Card>
      <Anchor component={Link} href={urls.account} size="sm">
        {t("account.title")}
      </Anchor>
    </Stack>
  )
}
