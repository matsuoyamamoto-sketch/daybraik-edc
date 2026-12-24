// クエリの画面の上のタブ（一覧・AI の下書き・集計。DS-07 11 章）。AI の下書きには承認待ちの件数を付ける
import { router } from "@inertiajs/react"
import { Badge, Group, Tabs } from "@mantine/core"
import type { QueryTabsProps } from "@/types/queries"

export default function QueryTabs({ tabs }: { tabs: QueryTabsProps }) {
  if (tabs.items.length < 2) return null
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
          <Tabs.Tab key={t.key} value={t.key} data-testid={`query-tab-${t.key}`}>
            <Group gap={6} wrap="nowrap">
              {t.label}
              {t.count ? (
                <Badge size="sm" color="violet" variant="filled" circle>
                  {t.count}
                </Badge>
              ) : null}
            </Group>
          </Tabs.Tab>
        ))}
      </Tabs.List>
    </Tabs>
  )
}
