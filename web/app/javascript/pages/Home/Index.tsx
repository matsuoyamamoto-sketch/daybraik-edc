// 試験の一覧（付与のある試験だけ。DS-01 4.3）。試験の作成・ライブラリへの入口
import { Link } from "@inertiajs/react"
import { Anchor, Badge, Button, Card, Group, Table, Text } from "@mantine/core"
import { IconBooks, IconPlus } from "@tabler/icons-react"
import type { ReactNode } from "react"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"
import { STUDY_STATUS_COLORS } from "@/lib/studyStatus"
import type { StudyStatus } from "@/types/lifecycle"

// queries: 未回答（施設）・確認待ち（発行者側）・AI の下書きの承認待ち（承認する人）の件数と画面へのリンク（DS-07 9 章・7.2）
type QueryCount = { status: string; count: number; label: string; url: string }
// review: 署名できる症例・SDV の未了・ロックの解除の承認待ち（DS-10）
type ReviewCount = { key: string; count: number; label: string; url: string }
type StudyRow = { id: number; oid: string; name: string; status: string; status_code: StudyStatus; url: string; members_url: string | null; queries: QueryCount[]; review: ReviewCount[] }
type Props = { studies: StudyRow[]; urls: { new_study: string | null; library: string | null } }

// 件数のリンク: 1 件以上は色のバッジ、0 件は淡い字だけ（対応の要る試験に目が行くように。段階 24-1。前は 0 件も灰色の枠のバッジ）
function CountBadge({ count, color, children }: { count: number; color: string; children: ReactNode }) {
  if (count === 0)
    return (
      <Text span size="xs" c="dimmed" data-zero>
        {children}
      </Text>
    )
  return (
    <Badge color={color} style={{ cursor: "pointer" }}>
      {children}
    </Badge>
  )
}

export default function HomeIndex({ studies, urls }: Props) {
  const t = useT()
  const withMembers = studies.some((s) => s.members_url)
  return (
    <>
      <PageHeader
        title={t("home.title")}
        actions={
          <>
            {urls.library && (
              <Button component={Link} href={urls.library} variant="default" leftSection={<IconBooks size={16} />}>
                {t("library.title")}
              </Button>
            )}
            {urls.new_study && (
              <Button component={Link} href={urls.new_study} leftSection={<IconPlus size={16} />}>
                {t("studies.new.title")}
              </Button>
            )}
          </>
        }
      />
      <Card withBorder padding={0}>
        {studies.length === 0 ? (
          <EmptyState>
            {t("home.no_studies")}
          </EmptyState>
        ) : (
          // 幅が足りないときは試験名を縮めずに横へ送る。利用者の画面へのリンクの列は、出す試験があるときだけ
          <Table.ScrollContainer minWidth={920}>
            <Table highlightOnHover verticalSpacing="sm" horizontalSpacing="md" className="edc-badge-full" data-testid="studies">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={140}>{t("home.oid")}</Table.Th>
                  <Table.Th miw={240}>{t("home.name")}</Table.Th>
                  <Table.Th w={100}>{t("home.status")}</Table.Th>
                  <Table.Th w={170}>{t("queries.title")}</Table.Th>
                  <Table.Th w={220}>{t("home.review_title")}</Table.Th>
                  {withMembers && <Table.Th w={110} />}
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {studies.map((s) => (
                  <Table.Tr key={s.id}>
                    <Table.Td>
                      <Anchor component={Link} href={s.url} fw={600}>
                        {s.oid}
                      </Anchor>
                    </Table.Td>
                    <Table.Td>{s.name}</Table.Td>
                    <Table.Td>
                      <Badge color={STUDY_STATUS_COLORS[s.status_code] ?? "gray"} data-testid={`home-status-${s.oid}`}>
                        {s.status}
                      </Badge>
                    </Table.Td>
                    <Table.Td>
                      <Group gap={6}>
                        {s.queries.map((q) => (
                          <Anchor key={q.status} component={Link} href={q.url} underline="never" data-testid={`home-queries-${s.oid}-${q.status}`}>
                            <CountBadge count={q.count} color={q.status === "open" ? "orange" : q.status === "drafts" ? "violet" : "blue"}>
                              {q.label}
                            </CountBadge>
                          </Anchor>
                        ))}
                      </Group>
                    </Table.Td>
                    <Table.Td>
                      <Group gap={6}>
                        {s.review.map((r) => (
                          <Anchor key={r.key} component={Link} href={r.url} underline="never" data-testid={`home-review-${s.oid}-${r.key}`}>
                            <CountBadge count={r.count} color={r.key === "signatures" ? "indigo" : r.key === "sdv" ? "teal" : "orange"}>
                              {r.label}
                            </CountBadge>
                          </Anchor>
                        ))}
                      </Group>
                    </Table.Td>
                    {withMembers && (
                      <Table.Td>
                        {s.members_url && (
                          <Anchor component={Link} href={s.members_url} size="sm">
                            {t("members.link")}
                          </Anchor>
                        )}
                      </Table.Td>
                    )}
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
