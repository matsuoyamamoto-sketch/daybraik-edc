// ビューアーの「概要」（DS-03 決定 7）: 試験の情報、Visit × フォームの表、Visit の一覧。
// 画面編集ができるときは Visit の一覧の行と、Visit × フォームの表の Visit の列の見出しに「編集」（名称・フォームの並び）を出す
// （見出しは 2026-12-18 のユーザーの依頼「見つけにくい」で足した。DS-03 決定 22）
import { Card, Code, Group, Stack, Table, Text, Title, Tooltip } from "@mantine/core"
import InfoTable from "@/components/InfoTable"
import EditButton from "@/components/spec/EditButton"
import { useT } from "@/lib/i18n"
import type { SpecOverviewView } from "@/types/spec_view"

export default function SpecOverview({ view }: { view: SpecOverviewView }) {
  const t = useT()
  const s = view.study
  return (
    <Stack gap="lg">
      <Card withBorder padding="lg" maw={960}>
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("study_build.viewer.study")}
          </Title>
          <InfoTable
            rows={[
              { label: t("study_build.viewer.study_name"), value: s.name },
              {
                label: t("study_build.viewer.protocol"),
                value: [s.protocol, s.protocol_title].filter(Boolean).join(" "),
              },
              { label: t("study_build.viewer.phase"), value: s.phase },
              {
                label: t("study_build.viewer.blinding"),
                value: `${s.blinding} / ${s.regulatory_category}`,
              },
              { label: t("study_build.viewer.languages"), value: s.languages },
              {
                label: t("study_build.viewer.retention_years"),
                value: s.retention_years,
              },
            ]}
          />
        </Stack>
      </Card>
      <Card withBorder padding="lg">
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("study_build.viewer.matrix")}
          </Title>
          <Text size="sm" c="dimmed">
            {t("study_build.viewer.matrix_hint")}
          </Text>
          <Table.ScrollContainer minWidth={Math.max(600, 220 + view.events.length * 90)}>
            <Table withColumnBorders withTableBorder verticalSpacing={4} data-testid="spec-matrix">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={220}>{t("study_build.viewer.form")}</Table.Th>
                  {view.events.map((e) => (
                    <Table.Th key={e.oid} ta="center" opacity={e.retired ? 0.5 : 1}>
                      <Text size="sm" fw={600}>
                        {e.name}
                      </Text>
                      <Group gap={4} justify="center" wrap="nowrap">
                        <Code fz="xs">{e.oid}</Code>
                        <EditButton elementKey={`event:${e.oid}`} name={e.name} place="matrix" />
                      </Group>
                    </Table.Th>
                  ))}
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {view.forms.map((f) => (
                  <Table.Tr key={f.oid} opacity={f.retired ? 0.5 : 1}>
                    <Table.Td>
                      <Code>{f.oid}</Code> {f.name}
                    </Table.Td>
                    {view.events.map((e) => {
                      const use = e.forms.find((x) => x.oid === f.oid)
                      return (
                        <Table.Td key={e.oid} ta="center">
                          {use &&
                            (use.retired ? (
                              <Tooltip label={use.retired}>
                                <Text span c="dimmed">
                                  ×
                                </Text>
                              </Tooltip>
                            ) : (
                              "●"
                            ))}
                        </Table.Td>
                      )
                    })}
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
        </Stack>
      </Card>
      <Card withBorder padding="lg">
        <Table.ScrollContainer minWidth={820}>
          <Table verticalSpacing={6} data-testid="spec-events">
            <Table.Thead>
              <Table.Tr>
                <Table.Th>{t("study_build.viewer.event")}</Table.Th>
                <Table.Th w={110}>{t("study_build.viewer.event_type")}</Table.Th>
                <Table.Th w={100}>{t("study_build.viewer.visitnum")}</Table.Th>
                <Table.Th>{t("study_build.viewer.window")}</Table.Th>
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {view.events.map((e) => (
                <Table.Tr key={e.oid} opacity={e.retired ? 0.55 : 1} data-testid={`spec-event-${e.oid}`}>
                  <Table.Td>
                    <Group gap="xs" wrap="nowrap">
                      <Text size="sm">
                        <Code>{e.oid}</Code> {e.name}
                      </Text>
                      <EditButton elementKey={`event:${e.oid}`} name={e.name} />
                    </Group>
                    {e.retired && (
                      <Text size="xs" c="dimmed">
                        {t("study_build.viewer.retired")}: {e.retired}
                      </Text>
                    )}
                  </Table.Td>
                  <Table.Td>{e.type}</Table.Td>
                  <Table.Td>{e.visitnum}</Table.Td>
                  <Table.Td>
                    {e.window}
                    {e.repeating && (
                      <Text size="xs" c="dimmed">
                        {e.repeating}
                      </Text>
                    )}
                  </Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        </Table.ScrollContainer>
      </Card>
    </Stack>
  )
}
