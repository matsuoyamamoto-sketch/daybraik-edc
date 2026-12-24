// 画面の見出し（題・説明・右側の操作）。題が文字ならブラウザのタブの題にもする
import { Head } from "@inertiajs/react"
import { Group, Stack, Text, Title } from "@mantine/core"
import type { ReactNode } from "react"

type Props = { title: ReactNode; description?: ReactNode; actions?: ReactNode }

export default function PageHeader({ title, description, actions }: Props) {
  return (
    <Group justify="space-between" align="flex-start" mb="md" wrap="nowrap" gap="md">
      {typeof title === "string" && <Head title={title} />}
      <Stack gap={4}>
        <Title order={2}>{title}</Title>
        {description && (
          <Text c="dimmed" size="sm">
            {description}
          </Text>
        )}
      </Stack>
      {actions && <Group gap="xs">{actions}</Group>}
    </Group>
  )
}
