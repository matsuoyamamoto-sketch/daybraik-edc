// 式の表示（DS-03 決定 7）: 読める形を上に、元の式を灰色で下に。読める形がなければ元の式だけ
import { Code, Stack, Text } from "@mantine/core"
import type { Expression } from "@/types/spec_view"

export default function Expr({ value, label }: { value: Expression | null; label?: string }) {
  if (!value) return null
  return (
    <Stack gap={2} data-testid="expr">
      <Text size="sm">
        {label && (
          <Text span size="xs" c="dimmed" mr={4}>
            {label}
          </Text>
        )}
        {value.text ?? value.raw}
      </Text>
      {value.text && (
        <Code c="dimmed" bg="transparent" p={0} fz="xs">
          {value.raw}
        </Code>
      )}
    </Stack>
  )
}
