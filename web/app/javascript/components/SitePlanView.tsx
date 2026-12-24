// 施設の一括の plan（件数・エラー・警告・変更。DS-04 6 章）。取り込みの確認と申請の内容で使う
import { Code, Stack, Table, Text, Title } from "@mantine/core"
import MessageList, { type SpecMessage } from "@/components/MessageList"
import { useT } from "@/lib/i18n"

export type SitePlan = {
  summary: string
  errors: SpecMessage[]
  warnings: SpecMessage[]
  changes: { kind: string; path: string; summary: string }[]
}

export default function SitePlanView({ plan }: { plan: SitePlan }) {
  const t = useT()
  return (
    <Stack gap="md">
      {plan.summary && (
        <Text fw={600} data-testid="plan-summary">
          {plan.summary}
        </Text>
      )}
      <MessageList tone="error" title={t("sites.plan.errors_title", { count: plan.errors.length })} messages={plan.errors} />
      <MessageList tone="warning" title={t("sites.plan.warnings_title", { count: plan.warnings.length })} messages={plan.warnings} />
      <Title order={3} size="h4">
        {t("sites.plan.changes_title", { count: plan.changes.length })}
      </Title>
      {plan.changes.length === 0 ? (
        <Text c="dimmed">{t("sites.plan.no_changes")}</Text>
      ) : (
        <Table.ScrollContainer minWidth={720}>
          <Table verticalSpacing="xs" data-testid="site-changes">
            <Table.Thead>
              <Table.Tr>
                <Table.Th w={160}>{t("sites.plan.change_kind")}</Table.Th>
                <Table.Th w={220}>{t("sites.plan.change_path")}</Table.Th>
                <Table.Th>{t("sites.plan.change_summary")}</Table.Th>
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {plan.changes.map((c, i) => (
                <Table.Tr key={`${c.path}-${i}`}>
                  <Table.Td>{c.kind}</Table.Td>
                  <Table.Td>
                    <Code>{c.path}</Code>
                  </Table.Td>
                  <Table.Td>{c.summary}</Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        </Table.ScrollContainer>
      )}
    </Stack>
  )
}
