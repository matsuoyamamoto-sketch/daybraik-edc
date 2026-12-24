// ビューアーの行の「編集」（画面編集。DS-03 決定 3・10）と「編集中」の印。最新の下書きの改訂で spec.define を持つ人だけに出す。
// 同じ要素の「編集」を 2 か所に置くときは place で目印（data-testid）を分ける（概要の Visit × フォームの表の見出し。2026-12-18）
import { ActionIcon, Badge, Group, Tooltip } from "@mantine/core"
import { IconPencil } from "@tabler/icons-react"
import { useT } from "@/lib/i18n"
import { useSpecEditContext } from "@/lib/specEdits"

export default function EditButton({ elementKey, name, place }: { elementKey: string; name: string | null; place?: string }) {
  const t = useT()
  const ctx = useSpecEditContext()
  if (!ctx.enabled) return null
  const label = t("study_build.edit.button_label", { name: name ?? elementKey })
  const id = place ? `${place}-${elementKey}` : elementKey
  return (
    <Group gap={4} wrap="nowrap" display="inline-flex">
      <Tooltip label={label}>
        <ActionIcon
          variant="subtle"
          size="sm"
          aria-label={label}
          onClick={() => ctx.open(elementKey, name ?? elementKey)}
          data-testid={`edit-${id}`}
        >
          <IconPencil size={14} />
        </ActionIcon>
      </Tooltip>
      {ctx.pending(elementKey) && (
        <Badge size="xs" color="yellow" variant="filled" data-testid={`pending-${id}`}>
          {t("study_build.edit.pending")}
        </Badge>
      )}
    </Group>
  )
}
