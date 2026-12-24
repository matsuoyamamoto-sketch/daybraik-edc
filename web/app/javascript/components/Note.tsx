// 画面に置いたままの説明（段階 24-3）: 左に線のある控えめなメモ。色付きのお知らせ（Alert）は誤り・警告だけに使う
// （入力画面のフォームの説明・行ごとの入力の案内・閲覧だけの知らせ）
import { Box, Group, Text } from "@mantine/core"
import { IconInfoCircle } from "@tabler/icons-react"
import type { ReactNode } from "react"

export default function Note({ children, color = "cyan", testId }: { children: ReactNode; color?: "cyan" | "gray"; testId?: string }) {
  return (
    <Box py={6} px="sm" style={{ borderLeft: `3px solid var(--mantine-color-${color}-${color === "cyan" ? 4 : 3})` }} data-testid={testId}>
      <Group gap={8} wrap="nowrap" align="flex-start">
        <IconInfoCircle size={16} color={`var(--mantine-color-${color}-7)`} style={{ flexShrink: 0, marginTop: 3 }} aria-hidden />
        <Text size="sm">{children}</Text>
      </Group>
    </Box>
  )
}
