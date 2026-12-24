// 署名の検証の記録（DS-12 8.5、DS-10 4.3）。毎晩の検証と、ここから求めた検証（種類 manual。audit.read）の結果の一覧
import { router } from "@inertiajs/react"
import { Badge, Card, Group, Pagination, Table, Text } from "@mantine/core"
import { IconShieldCheck } from "@tabler/icons-react"
import EmptyState from "@/components/EmptyState"
import PostButton from "@/components/PostButton"
import AuditHeader from "@/components/audit/AuditHeader"
import { useT } from "@/lib/i18n"
import type { VerificationsProps } from "@/types/audit"

export default function AuditVerifications({ scope, tabs, rows, list, urls }: VerificationsProps) {
  const t = useT()
  const pages = Math.max(1, Math.ceil(list.total / list.per_page))
  return (
    <>
      <AuditHeader scope={scope} tabs={tabs} />
      <Group justify="space-between" align="flex-start" mb="md" wrap="nowrap">
        <Text size="sm" c="dimmed">
          {t("audit.verifications.intro")}
        </Text>
        <PostButton
          url={urls.verify}
          size="sm"
          flex="none"
          leftSection={<IconShieldCheck size={16} />}
          confirm={{ title: t("audit.verifications.run"), body: t("audit.verifications.run_confirm"), ok: t("audit.verifications.run"), cancel: t("common.cancel") }}
          data-testid="verify-now"
        >
          {t("audit.verifications.run")}
        </PostButton>
      </Group>
      <Card withBorder padding={0}>
        <Text size="sm" c="dimmed" px="md" py="xs">
          {t("audit.verifications.total", { n: list.total })}
        </Text>
        {rows.length === 0 ? (
          <EmptyState>
            {t("audit.verifications.empty")}
          </EmptyState>
        ) : (
          <Table verticalSpacing="xs" data-testid="verification-rows">
            <Table.Thead>
              <Table.Tr>
                <Table.Th w={180}>{t("audit.verifications.col_at")}</Table.Th>
                <Table.Th w={110}>{t("audit.verifications.col_kind")}</Table.Th>
                <Table.Th w={150}>{t("audit.verifications.col_by")}</Table.Th>
                <Table.Th w={110} ta="right">
                  {t("audit.verifications.col_checked")}
                </Table.Th>
                <Table.Th w={90} ta="right">
                  {t("audit.verifications.col_mismatches")}
                </Table.Th>
                <Table.Th w={100}>{t("audit.verifications.col_result")}</Table.Th>
                <Table.Th>{t("audit.verifications.col_ids")}</Table.Th>
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {rows.map((r) => (
                <Table.Tr key={r.id} data-testid={`verification-row-${r.id}`}>
                  <Table.Td className="edc-num">{r.at}</Table.Td>
                  <Table.Td>{r.kind_label}</Table.Td>
                  <Table.Td>{r.by}</Table.Td>
                  <Table.Td ta="right" className="edc-num">
                    {r.checked}
                  </Table.Td>
                  <Table.Td ta="right" className="edc-num">
                    {r.mismatches}
                  </Table.Td>
                  <Table.Td>
                    <Badge color={r.result === "match" ? "teal" : "red"} variant="light">
                      {r.result_label}
                    </Badge>
                  </Table.Td>
                  <Table.Td>
                    <Text size="xs" ff="monospace" lineClamp={2} style={{ wordBreak: "break-all" }}>
                      {r.ids.join(", ")}
                    </Text>
                  </Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        )}
        {pages > 1 && (
          <Group justify="center" p="sm">
            <Pagination total={pages} value={list.page} onChange={(p) => router.get(urls.index, p > 1 ? { page: String(p) } : {})} />
          </Group>
        )}
      </Card>
    </>
  )
}
