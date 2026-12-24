// ビューアーの「変更点」（DS-03 決定 7、6 章）: 前の改訂との差分を、要素ごとに分類・注意と属性の前後で読める形にする
import { Badge, Card, Code, Group, Stack, Text, Title } from "@mantine/core"
import AttrTable from "@/components/spec/AttrTable"
import { useT } from "@/lib/i18n"
import type { SpecChange } from "@/types/spec_view"

const OP_COLOR = { add: "teal", change: "blue", remove: "red" } as const

export default function SpecChanges({ title, changes, hasBase }: { title: string; changes: SpecChange[]; hasBase: boolean }) {
  const t = useT()
  return (
    <Stack gap="md">
      <Title order={3} size="h4">
        {title}
      </Title>
      {!hasBase && <Text c="dimmed">{t("study_build.viewer.no_base")}</Text>}
      {hasBase && changes.length === 0 && <Text c="dimmed">{t("study_build.changes.none")}</Text>}
      {changes.length > 0 && (
        <Text size="sm" c="dimmed">
          {t("study_build.viewer.change_count", { count: changes.length })}
        </Text>
      )}
      {changes.map((c) => (
        <Card
          key={c.key}
          withBorder
          padding="md"
          bg={c.breaking ? "var(--mantine-color-red-0)" : undefined}
          data-testid={`spec-change-${c.key}`}
        >
          <Stack gap={6}>
            <Group gap="xs">
              <Badge color={OP_COLOR[c.op]} variant="light">
                {c.op_label}
              </Badge>
              <Text size="sm" c="dimmed">
                {c.kind}
              </Text>
              <Text fw={600}>{c.name}</Text>
              <Code fz="xs">{c.key}</Code>
            </Group>
            <Text size="sm" c={c.breaking ? "red.8" : undefined}>
              {t("study_build.changes.migration")}: {c.migration}
              {c.breaking && ` ${t("study_build.changes.breaking")}`}
            </Text>
            {c.notes.map((n) => (
              <Text key={n} size="sm" c="orange.8">
                {n}
              </Text>
            ))}
            {c.details.length > 0 && <AttrTable rows={c.details} />}
          </Stack>
        </Card>
      ))}
    </Stack>
  )
}
