// 属性ごとの前と後の表（式は読める形と元の式）。ビューアーの「変更点」とレビューの画面で使う。
// show が before / after のときは、その側の列だけ（追加した要素の内容、削除する前の内容）
import { Table, Text } from "@mantine/core"
import Expr from "@/components/spec/Expr"
import { useT } from "@/lib/i18n"
import type { SpecChangeDetail } from "@/types/spec_view"

function Value({ detail, side }: { detail: SpecChangeDetail; side: "before" | "after" }) {
  if (detail.expression) {
    const v = detail[side]
    return v ? <Expr value={v} /> : <Text size="sm">-</Text>
  }
  return (
    <Text size="sm" style={{ whiteSpace: "pre-wrap", wordBreak: "break-word" }}>
      {detail[side]}
    </Text>
  )
}

type Props = {
  rows: SpecChangeDetail[]
  show?: "both" | "before" | "after"
  beforeLabel?: string
  afterLabel?: string
}

export default function AttrTable({ rows, show = "both", beforeLabel, afterLabel }: Props) {
  const t = useT()
  const before = show !== "after"
  const after = show !== "before"
  const tint = show === "both"
  return (
    <Table.ScrollContainer minWidth={720}>
      <Table verticalSpacing={4} withTableBorder layout="fixed">
        <Table.Thead>
          <Table.Tr>
            <Table.Th w={160}>{t("study_build.viewer.attr")}</Table.Th>
            {before && <Table.Th>{beforeLabel ?? t("study_build.viewer.before")}</Table.Th>}
            {after && <Table.Th>{afterLabel ?? t("study_build.viewer.after")}</Table.Th>}
          </Table.Tr>
        </Table.Thead>
        <Table.Tbody>
          {rows.map((d) => (
            <Table.Tr key={d.attr}>
              <Table.Td>{d.attr}</Table.Td>
              {before && (
                <Table.Td bg={tint ? "var(--mantine-color-red-0)" : undefined}>
                  <Value detail={d} side="before" />
                </Table.Td>
              )}
              {after && (
                <Table.Td bg={tint ? "var(--mantine-color-green-0)" : undefined}>
                  <Value detail={d} side="after" />
                </Table.Td>
              )}
            </Table.Tr>
          ))}
        </Table.Tbody>
      </Table>
    </Table.ScrollContainer>
  )
}
