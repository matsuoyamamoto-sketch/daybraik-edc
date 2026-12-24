// パネルの中の JSON・長い値（折り返し、高さを限る）
import { Code } from "@mantine/core"

export default function JsonBlock({ text, testId }: { text: string; testId?: string }) {
  return (
    <Code block style={{ whiteSpace: "pre-wrap", wordBreak: "break-all", maxHeight: 360, overflow: "auto" }} data-testid={testId}>
      {text}
    </Code>
  )
}
