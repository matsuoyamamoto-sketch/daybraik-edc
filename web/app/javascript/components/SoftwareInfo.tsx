// 動いているソフトの版と、ソースの入手先（AGPLv3 の 13 条。OI-D16）。ソースの URL が設定されていなければ版だけ、版も分からなければ何も出さない
//   compact: たたんだサイドバー（アイコンだけ。マウスを重ねると版）
import { ActionIcon, Anchor, Text, Tooltip } from "@mantine/core"
import { IconCode } from "@tabler/icons-react"
import type { Translate } from "@/lib/i18n"
import type { SoftwareInfoData } from "@/types"

type Props = { name: string; software: SoftwareInfoData; t: Translate; compact?: boolean }

export default function SoftwareInfo({ name, software, t, compact = false }: Props) {
  const { version, source_url, license } = software
  const label = [name, version].filter(Boolean).join(" ")
  if (compact) {
    if (!source_url) return null
    return (
      <Tooltip label={`${label} · ${t("layout.source_code")}`} position="right" withArrow>
        <ActionIcon component="a" href={source_url} target="_blank" rel="noopener noreferrer" variant="subtle" color="gray"
          aria-label={t("layout.source_code")} data-testid="software-source">
          <IconCode size={18} />
        </ActionIcon>
      </Tooltip>
    )
  }
  if (!version && !source_url) return null
  return (
    <Text size="xs" c="dimmed" data-testid="software-info">
      {label}
      {source_url && (
        <>
          {" · "}
          <Anchor href={source_url} target="_blank" rel="noopener noreferrer" size="xs" data-testid="software-source">
            {t("layout.source_code")}
          </Anchor>
          {license && ` · ${license}`}
        </>
      )}
    </Text>
  )
}
