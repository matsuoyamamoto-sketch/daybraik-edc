// ビューアーの「コードリスト」「チェック」のしぼり込みの帯（DS-03 11 章。2026-12-13 のユーザーの選択: 文字で探す＋条件）。
// 文字で探す欄・条件（children）・しぼったときの件数を 1 行に並べる。入力画面のログ形式の行の帯と同じ見た目
import { Group, Text, TextInput } from "@mantine/core"
import { IconSearch } from "@tabler/icons-react"
import type { ReactNode } from "react"
import { useT } from "@/lib/i18n"

// 空白で区切った語がすべて、どれかの値に含まれるか（全角・半角と大文字・小文字を区別しない）
export function matchText(values: (string | null | undefined)[], query: string): boolean {
  const fold = (s: string) => s.normalize("NFKC").toLowerCase()
  const words = fold(query).split(/\s+/).filter(Boolean)
  if (words.length === 0) return true
  const hay = values.filter((v): v is string => v != null && v !== "").map(fold)
  return words.every((w) => hay.some((v) => v.includes(w)))
}

// フォームの選択肢（OID と名前）
export type FormOption = { oid: string; name: string | null }
export const formChoices = (forms: FormOption[], used: Set<string>) =>
  forms.filter((f) => used.has(f.oid)).map((f) => ({ value: f.oid, label: [f.oid, f.name].filter(Boolean).join(" ") }))

type Props = {
  testId: string
  query: string
  onQuery: (v: string) => void
  shown: number
  total: number
  children?: ReactNode
}

export default function SpecFilterBar({ testId, query, onQuery, shown, total, children }: Props) {
  const t = useT()
  return (
    <Group gap="sm" wrap="wrap" data-testid={testId}>
      <TextInput
        size="xs"
        w={240}
        leftSection={<IconSearch size={14} />}
        placeholder={t("study_build.viewer.filter.search")}
        aria-label={t("study_build.viewer.filter.search")}
        value={query}
        onChange={(e) => onQuery(e.currentTarget.value)}
        data-testid={`${testId}-search`}
      />
      {children}
      {shown !== total && (
        <Text size="xs" c="dimmed" ml="auto" data-testid={`${testId}-count`}>
          {t("study_build.viewer.filter.count", { shown, n: total })}
        </Text>
      )}
    </Group>
  )
}
