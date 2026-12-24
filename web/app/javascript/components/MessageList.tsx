// 検査の結果（エラー・警告）の一覧。位置（path）と内容
import { Alert, Code, List } from "@mantine/core"
import { IconAlertTriangle, IconInfoCircle } from "@tabler/icons-react"

export type SpecMessage = { path: string; message: string; severity?: string }

export default function MessageList({ title, messages, tone }: { title: string; messages: SpecMessage[]; tone: "error" | "warning" }) {
  if (messages.length === 0) return null
  return (
    <Alert
      color={tone === "error" ? "red" : "yellow"}
      variant="light"
      title={title}
      icon={tone === "error" ? <IconAlertTriangle size={18} /> : <IconInfoCircle size={18} />}
      data-testid={`spec-${tone}s`}
    >
      <List size="sm" spacing={4}>
        {messages.map((m, i) => (
          <List.Item key={`${m.path}-${i}`}>
            {m.severity && `${m.severity} `}
            <Code>{m.path}</Code> {m.message}
          </List.Item>
        ))}
      </List>
    </Alert>
  )
}
