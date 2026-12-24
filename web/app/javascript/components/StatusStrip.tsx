// メインの上の細い帯（段階 24-2。前は角の丸い塗りの大きな枠）: 非盲検・テスト用の役・終了した試験。1 行・全幅・角なし。
// 色と文言と操作（ボタン・リンク）は前のまま、白い字とのコントラストを取った濃い地。並べると上から順に重なる
import { Box, Group, Text } from "@mantine/core"
import type { ReactNode } from "react"

type Props = { bg: string; icon: ReactNode; children: ReactNode; action?: ReactNode; testId?: string }

export default function StatusStrip({ bg, icon, children, action, testId }: Props) {
  return (
    <Box bg={bg} c="white" px="lg" py={6} mih={34} data-testid={testId} role="status">
      <Group gap="sm" wrap="nowrap" justify="space-between" mih={22}>
        <Group gap="xs" wrap="nowrap" style={{ minWidth: 0 }}>
          <Box style={{ display: "flex", flexShrink: 0 }} aria-hidden>
            {icon}
          </Box>
          <Text size="sm" c="white" fw={500}>
            {children}
          </Text>
        </Group>
        {action}
      </Group>
    </Box>
  )
}
