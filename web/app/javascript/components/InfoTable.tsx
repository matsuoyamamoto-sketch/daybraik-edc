// 項目と値の縦の表（試験の情報・利用者の情報など）
import { Table } from "@mantine/core"
import type { ReactNode } from "react"

export type InfoRow = { label: string; value: ReactNode }

export default function InfoTable({ rows, labelWidth = 220 }: { rows: InfoRow[]; labelWidth?: number }) {
  return (
    <Table variant="vertical" layout="fixed" withRowBorders>
      <Table.Tbody>
        {rows.map((row) => (
          <Table.Tr key={row.label}>
            <Table.Th w={labelWidth}>{row.label}</Table.Th>
            <Table.Td>{row.value}</Table.Td>
          </Table.Tr>
        ))}
      </Table.Tbody>
    </Table>
  )
}
