// クエリの窓（QueryPanel。幅 QUERY_PANEL_WIDTH 480px）を開いている間、本文を左に寄せて窓と横に並べるか（入力画面とクエリ一覧。
// 段階 24-3・24-4）。本文が約 600px 残る幅だけ横に並べる: サイドバーを広げていれば 87.5em（1400px）以上、アイコンの列にたたんで
// いれば 75em（1200px）以上。それより狭ければ前と同じく窓を本文に重ねる
import { useMediaQuery } from "@mantine/hooks"
import { useNavRail } from "@/layout/shell"

export const SPLIT_MIN_WIDTH = { wide: "87.5em", rail: "75em" } as const

export function useQuerySplit(open: boolean): boolean {
  const rail = useNavRail()
  const wide = useMediaQuery(`(min-width: ${rail ? SPLIT_MIN_WIDTH.rail : SPLIT_MIN_WIDTH.wide})`, false)
  return open && wide
}
