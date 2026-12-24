// 割付（非盲検）の画面の上のタブ（割付の一覧・割付表・リプレイ検証・シミュレーション・出力。DS-09 12 章）。群ごとの割付で割付が
// 2 つ以上なら、タブの上で割付を選ぶ（DS-09 決定 22。割付の一覧・割付表・リプレイ検証・シミュレーションは割付ごと）
import { router } from "@inertiajs/react"
import { Group, SegmentedControl, Tabs, Text } from "@mantine/core"
import { useT } from "@/lib/i18n"
import type { UnblindedTabs as TabsProps } from "@/types/randomization"

export default function UnblindedTabs({ tabs }: { tabs: TabsProps }) {
  const t = useT()
  const rands = tabs.rands
  return (
    <>
      {rands && (
        <Group gap="sm" mb="sm" data-testid="rand-select">
          <Text size="sm" fw={600}>
            {t("randomization.unblinded.select")}
          </Text>
          <SegmentedControl
            size="xs"
            color="orange"
            value={rands.active}
            onChange={(id) => {
              const r = rands.items.find((x) => x.id === id)
              if (r && id !== rands.active) router.visit(r.url)
            }}
            data={rands.items.map((r) => ({ value: r.id, label: r.label ?? r.id }))}
          />
        </Group>
      )}
      <Tabs
        value={tabs.active}
        color="orange"
        onChange={(key) => {
          const tab = tabs.items.find((x) => x.key === key)
          if (tab && key !== tabs.active) router.visit(tab.url)
        }}
        mb="md"
      >
        <Tabs.List>
          {tabs.items.map((x) => (
            <Tabs.Tab key={x.key} value={x.key} data-testid={`rand-tab-${x.key}`}>
              {x.label}
            </Tabs.Tab>
          ))}
        </Tabs.List>
      </Tabs>
    </>
  )
}
