// spec の差分の表（取り込みの確認と版の画面。DS-03 6 章・7 章）。既存データに影響する変更は赤で示す
import { Code, Table, Text } from "@mantine/core"
import { useT } from "@/lib/i18n"

export type ChangeRow = { path: string; op: string; summary: string; migration: string | null; breaking: boolean; notes: string }

export default function ChangesTable({ rows }: { rows: ChangeRow[] }) {
  const t = useT()
  if (rows.length === 0) return <Text c="dimmed">{t("study_build.changes.none")}</Text>
  return (
    <Table.ScrollContainer minWidth={820}>
      <Table verticalSpacing="xs" data-testid="changes">
        <Table.Thead>
          <Table.Tr>
            <Table.Th w={80}>{t("study_build.changes.op")}</Table.Th>
            <Table.Th>{t("study_build.changes.path")}</Table.Th>
            <Table.Th>{t("study_build.changes.summary")}</Table.Th>
            <Table.Th w={180}>{t("study_build.changes.migration")}</Table.Th>
            <Table.Th>{t("study_build.changes.notes")}</Table.Th>
          </Table.Tr>
        </Table.Thead>
        <Table.Tbody>
          {rows.map((c, i) => (
            <Table.Tr key={`${c.path}-${i}`} bg={c.breaking ? "var(--mantine-color-red-0)" : undefined}>
              <Table.Td>{c.op}</Table.Td>
              <Table.Td>
                <Code>{c.path}</Code>
              </Table.Td>
              <Table.Td>{c.summary}</Table.Td>
              <Table.Td c={c.breaking ? "red.8" : undefined}>
                {c.migration ?? ""}
                {c.breaking && ` ${t("study_build.changes.breaking")}`}
              </Table.Td>
              <Table.Td>
                <Text size="sm">{c.notes}</Text>
              </Table.Td>
            </Table.Tr>
          ))}
        </Table.Tbody>
      </Table>
    </Table.ScrollContainer>
  )
}
