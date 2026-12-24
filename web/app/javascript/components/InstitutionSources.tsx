// 医療機関の辞書の出典（公共データ利用規約（第1.0版）。加工して作ったことと元の公開データの名前・URL。DS-04 21 章）。
// 辞書の画面と、辞書から候補を出す施設の追加の画面に出す
import { Anchor, List, Stack, Text } from "@mantine/core"
import { useT } from "@/lib/i18n"

export type InstitutionSource = { label: string; url: string }

export default function InstitutionSources({ sources }: { sources: InstitutionSource[] }) {
  const t = useT()
  return (
    <Stack gap={4} data-testid="institution-attribution">
      <Text size="xs" c="dimmed">
        {t("institutions.attribution")}
      </Text>
      <List size="xs" c="dimmed">
        {sources.map((s) => (
          <List.Item key={s.url}>
            {s.label}
            {t("common.paren_open")}
            <Anchor href={s.url} target="_blank" rel="noreferrer" size="xs">
              {s.url}
            </Anchor>
            {t("common.paren_close")}
          </List.Item>
        ))}
      </List>
    </Stack>
  )
}
