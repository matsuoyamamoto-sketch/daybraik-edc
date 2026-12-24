// この環境の MCP（2026-12-13・23 のユーザーの選択）: Claude Code では環境（開発・UAT・本番）ごとに別の名前で使い、それぞれでログインして
// 認可する（認可は環境ごとの DB にあり、ほかの環境の認可では使えない）。「Claude Code を開く」の窓と「接続中のアプリ」の画面に、
// この環境の名前・URL・起動用プログラムの準備のコマンド・（使わないときの）登録のコマンドを出して、ほかの環境の MCP との取り違えを防ぐ。値はサーバ（config/mcp.yml）が決める
import { ActionIcon, Code, CopyButton, Group, Paper, Stack, Text, Tooltip } from "@mantine/core"
import { IconCheck, IconCopy } from "@tabler/icons-react"
import type { Translate } from "@/lib/i18n"
import type { McpServer } from "@/types"

function Command({ value, testId, t }: { value: string; testId: string; t: Translate }) {
  return (
    <Group gap={4} wrap="nowrap" align="flex-start">
      <Code block fz="xs" style={{ flex: 1, whiteSpace: "pre-wrap", wordBreak: "break-all" }} data-testid={testId}>
        {value}
      </Code>
      <CopyButton value={value}>
        {({ copied, copy }) => (
          <Tooltip label={copied ? t("mcp_server.copied") : t("mcp_server.copy")} withArrow>
            <ActionIcon variant="subtle" color={copied ? "teal" : "gray"} onClick={copy} aria-label={t("mcp_server.copy")}>
              {copied ? <IconCheck size={16} /> : <IconCopy size={16} />}
            </ActionIcon>
          </Tooltip>
        )}
      </CopyButton>
    </Group>
  )
}

export default function McpServerInfo({ server, t }: { server: McpServer | null | undefined; t: Translate }) {
  if (!server) return null
  return (
    <Paper withBorder p="sm" radius="sm" bg="gray.0" data-testid="mcp-server">
      <Stack gap={6}>
        <Group gap="xs" wrap="wrap">
          <Text size="sm" fw={600}>
            {t("mcp_server.title")}
          </Text>
          <Code fz="sm" data-testid="mcp-server-name">
            {server.name}
          </Code>
          <Text size="sm" c="dimmed" className="edc-num" data-testid="mcp-server-url">
            {server.url}
          </Text>
        </Group>
        <Text size="sm">{t("mcp_server.separate", { name: server.name })}</Text>
        <Text size="xs" c="dimmed">
          {t("mcp_server.setup_help", { name: server.name })}
        </Text>
        <Command value={server.setup_command} testId="mcp-server-setup" t={t} />
        <Text size="xs" c="dimmed">
          {t("mcp_server.add_help", { name: server.name })}
        </Text>
        <Command value={server.add_command} testId="mcp-server-command" t={t} />
      </Stack>
    </Paper>
  )
}
