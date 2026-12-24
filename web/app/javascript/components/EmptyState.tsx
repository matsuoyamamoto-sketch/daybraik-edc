// 一覧が 0 件のときの表示（段階 24-1。前は灰色の文字だけ）: 淡いアイコン・1 行の説明・次の操作（絞り込みの解除など。あれば）
import { Stack, Text, ThemeIcon } from "@mantine/core"
import { IconInbox } from "@tabler/icons-react"
import type { ReactNode } from "react"

type Props = { children: ReactNode; icon?: ReactNode; action?: ReactNode; testId?: string }

export default function EmptyState({ children, icon, action, testId }: Props) {
  return (
    <Stack align="center" gap="xs" px="lg" py="xl" data-testid={testId}>
      <ThemeIcon variant="light" color="gray" size={40} radius="xl" aria-hidden>
        {icon ?? <IconInbox size={22} stroke={1.5} />}
      </ThemeIcon>
      <Text c="dimmed" size="sm" ta="center">
        {children}
      </Text>
      {action}
    </Stack>
  )
}
