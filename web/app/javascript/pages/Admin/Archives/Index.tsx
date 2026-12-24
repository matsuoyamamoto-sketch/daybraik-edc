// 全体のアーカイブの一覧（DS-13 10・11 章。段階 16 の 16-5。2026-12-18 のユーザーの選択「共通のサイドバーに一覧と詳細」）。
// 管理者権限のアーカイブの管理・承認を持つ人。試験・番号・状態・満了日・保持期限・満了前の通知・決定を待つ申請を並べ、番号から詳細へ
import { Link } from "@inertiajs/react"
import { Anchor, Badge, Card, Group, Table, Text } from "@mantine/core"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"
import { ARCHIVE_COLORS } from "@/lib/archiveColors"
import type { ArchiveListRow, ArchiveNotices } from "@/types/archives"

type Props = { archives: ArchiveListRow[]; can_manage: boolean; can_approve: boolean }

export default function ArchivesIndex({ archives }: Props) {
  const t = useT()
  return (
    <>
      <PageHeader title={t("archives.title")} description={t("archives.intro")} />
      <Card withBorder padding={0} maw={1200}>
        {archives.length === 0 ? (
          <EmptyState testId="archives-none">{t("archives.none")}</EmptyState>
        ) : (
          <Table.ScrollContainer minWidth={960}>
            <Table verticalSpacing={6} highlightOnHover data-testid="archives-table">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>{t("archives.columns.study")}</Table.Th>
                  <Table.Th>{t("archives.columns.number")}</Table.Th>
                  <Table.Th>{t("archives.columns.status")}</Table.Th>
                  <Table.Th>{t("archives.columns.retain_until")}</Table.Th>
                  <Table.Th>{t("archives.columns.object_lock_until")}</Table.Th>
                  <Table.Th>{t("archives.columns.notices")}</Table.Th>
                  <Table.Th>{t("archives.columns.pending")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {archives.map((a) => (
                  <Table.Tr key={a.number} data-testid={`archive-row-${a.number}`}>
                    <Table.Td>
                      <Text size="sm" fw={600}>
                        {a.study.oid}
                      </Text>
                      <Text size="xs" c="dimmed">
                        {a.study.name}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      <Anchor component={Link} href={a.url} size="sm" ff="monospace" data-testid={`archive-link-${a.number}`}>
                        {a.number}
                      </Anchor>
                      {!a.current && (
                        <Text size="xs" c="dimmed">
                          {t("archives.not_current")}
                        </Text>
                      )}
                    </Table.Td>
                    <Table.Td>
                      <Badge variant="light" color={ARCHIVE_COLORS[a.status] ?? "gray"} miw="max-content">
                        {t(`lifecycle.archive.statuses.${a.status}`)}
                      </Badge>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">{a.retain_until ?? "—"}</Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">{a.object_lock_until ?? "—"}</Text>
                    </Table.Td>
                    <Table.Td>
                      <NoticeBadges n={a.notices} />
                    </Table.Td>
                    <Table.Td>
                      {a.pending ? (
                        <Badge variant="light" color="orange" data-testid={`archive-pending-${a.number}`}>
                          {t(`lifecycle.kinds.${a.pending}`)}
                        </Badge>
                      ) : (
                        <Text size="sm" c="dimmed">
                          —
                        </Text>
                      )}
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
        )}
      </Card>
    </>
  )
}

// 満了前の通知（180 日前・30 日前）を送った印。まだなら「まだ」
function NoticeBadges({ n }: { n: ArchiveNotices }) {
  const t = useT()
  if (!n.d180 && !n.d30)
    return (
      <Text size="sm" c="dimmed">
        {t("archives.notice_none")}
      </Text>
    )
  return (
    <Group gap={4}>
      {n.d180 && (
        <Badge size="sm" variant="outline" color="yellow" title={n.d180}>
          {t("archives.notice_180")}
        </Badge>
      )}
      {n.d30 && (
        <Badge size="sm" variant="outline" color="red" title={n.d30}>
          {t("archives.notice_30")}
        </Badge>
      )}
    </Group>
  )
}
