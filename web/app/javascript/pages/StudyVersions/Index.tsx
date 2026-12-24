// 試験定義の版の一覧（DS-03 11 章、URS-REL-006）。CSV でも書き出す
import { Link } from "@inertiajs/react"
import { Anchor, Badge, Button, Card, Stack, Table } from "@mantine/core"
import { IconDownload } from "@tabler/icons-react"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"

type VersionRow = {
  id: number
  label: string
  url: string
  kind: string
  created_at: string
  created_by: string | null
  channel: string
  change_reason: string
  unreviewed: number
}
type Props = { study: { id: number; oid: string }; versions: VersionRow[]; urls: { csv: string } }

export default function StudyVersionsIndex({ study, versions, urls }: Props) {
  const t = useT()
  return (
    <Stack gap="md">
      <PageHeader
        title={t("study_build.versions.title", { oid: study.oid })}
        actions={
          // CSV はファイルの取り出し（Inertia の画面の移動にしない）
          <Button component="a" href={urls.csv} variant="default" leftSection={<IconDownload size={16} />}>
            {t("study_build.versions.csv")}
          </Button>
        }
      />
      <Card withBorder padding={0}>
        {versions.length === 0 ? (
          <EmptyState>
            {t("study_build.versions.none")}
          </EmptyState>
        ) : (
          <Table.ScrollContainer minWidth={900}>
            <Table highlightOnHover verticalSpacing="sm" horizontalSpacing="md" data-testid="versions">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={90}>{t("study_build.versions.label")}</Table.Th>
                  <Table.Th w={100}>{t("study_build.versions.kind")}</Table.Th>
                  <Table.Th w={170}>{t("study_build.versions.created_at")}</Table.Th>
                  <Table.Th w={200}>{t("study_build.versions.created_by")}</Table.Th>
                  <Table.Th w={80}>{t("study_build.versions.channel")}</Table.Th>
                  <Table.Th>{t("study_build.versions.change_reason")}</Table.Th>
                  <Table.Th w={110}>{t("study_build.versions.unreviewed")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {versions.map((v) => (
                  <Table.Tr key={v.id}>
                    <Table.Td>
                      <Anchor component={Link} href={v.url} fw={600}>
                        {v.label}
                      </Anchor>
                    </Table.Td>
                    <Table.Td>{v.kind}</Table.Td>
                    <Table.Td>{v.created_at}</Table.Td>
                    <Table.Td>{v.created_by}</Table.Td>
                    <Table.Td>{v.channel}</Table.Td>
                    <Table.Td style={{ whiteSpace: "pre-wrap" }}>{v.change_reason}</Table.Td>
                    <Table.Td>
                      {v.unreviewed > 0 ? (
                        <Badge color="orange" variant="light">
                          {v.unreviewed}
                        </Badge>
                      ) : (
                        0
                      )}
                    </Table.Td>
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
