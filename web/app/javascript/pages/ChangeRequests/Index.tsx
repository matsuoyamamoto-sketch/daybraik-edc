// 申請の一覧（DS-04 7 章、8 章）。本番の MCP の一括操作・症例の施設の移動の申請
import { Link } from "@inertiajs/react"
import { Anchor, Badge, Card, Stack, Table } from "@mantine/core"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"

export const REQUEST_COLORS: Record<string, string> = { pending: "orange", approved: "teal", rejected: "red", withdrawn: "gray" }

type RequestRow = {
  id: number
  label: string
  url: string
  kind: string
  status: string
  status_code: string
  summary: string
  requester: string
  requested_at: string
  decider: string | null
}

export default function ChangeRequestsIndex({ study, requests }: { study: { id: number; oid: string }; requests: RequestRow[] }) {
  const t = useT()
  return (
    <Stack gap="md">
      <PageHeader title={t("change_requests.index.title", { oid: study.oid })} description={t("change_requests.index.intro")} />
      <Card withBorder padding={0}>
        {requests.length === 0 ? (
          <EmptyState>
            {t("change_requests.index.empty")}
          </EmptyState>
        ) : (
          <Table.ScrollContainer minWidth={1000}>
            <Table highlightOnHover verticalSpacing="sm" horizontalSpacing="md" data-testid="change-requests">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={110}>{t("change_requests.fields.id")}</Table.Th>
                  <Table.Th w={160}>{t("change_requests.fields.kind")}</Table.Th>
                  <Table.Th w={110}>{t("change_requests.fields.status")}</Table.Th>
                  <Table.Th>{t("change_requests.fields.summary")}</Table.Th>
                  <Table.Th>{t("change_requests.fields.requester")}</Table.Th>
                  <Table.Th w={190}>{t("change_requests.fields.requested_at")}</Table.Th>
                  <Table.Th>{t("change_requests.fields.decider")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {requests.map((r) => (
                  <Table.Tr key={r.id}>
                    <Table.Td>
                      <Anchor component={Link} href={r.url} fw={600}>
                        {r.label}
                      </Anchor>
                    </Table.Td>
                    <Table.Td>{r.kind}</Table.Td>
                    <Table.Td>
                      <Badge variant="light" color={REQUEST_COLORS[r.status_code] ?? "gray"}>
                        {r.status}
                      </Badge>
                    </Table.Td>
                    <Table.Td>{r.summary}</Table.Td>
                    <Table.Td>{r.requester}</Table.Td>
                    <Table.Td>{r.requested_at}</Table.Td>
                    <Table.Td>{r.decider ?? "-"}</Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
        )}
      </Card>
    </Stack>
  )
}
