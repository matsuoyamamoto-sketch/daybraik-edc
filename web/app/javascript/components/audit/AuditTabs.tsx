// 監査証跡の画面の上のタブ（監査証跡・アクセスログ・署名の検証・MCP の plan。全体の画面は前の 2 つ。DS-12 8 章）
import { router } from "@inertiajs/react"
import { Tabs } from "@mantine/core"
import type { AuditTabs as AuditTabsProps } from "@/types/audit"

export default function AuditTabs({ tabs }: { tabs: AuditTabsProps }) {
  return (
    <Tabs
      value={tabs.active}
      onChange={(key) => {
        const tab = tabs.items.find((t) => t.key === key)
        if (tab && key !== tabs.active) router.visit(tab.url)
      }}
      mb="md"
    >
      <Tabs.List>
        {tabs.items.map((t) => (
          <Tabs.Tab key={t.key} value={t.key} data-testid={`audit-tab-${t.key}`}>
            {t.label}
          </Tabs.Tab>
        ))}
      </Tabs.List>
    </Tabs>
  )
}

// 今のタブの URL（絞り込みの送り先）
export const activeUrl = (tabs: AuditTabsProps) => tabs.items.find((t) => t.key === tabs.active)?.url ?? ""
