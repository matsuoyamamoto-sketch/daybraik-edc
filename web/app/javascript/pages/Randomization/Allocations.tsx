// 割付の一覧（非盲検。DS-09 12 章）: 割付の順に群・層。群ごと・層ごとの割付数。開いたことはアクセスログ（unblinded_view）に残る
import { Alert, Badge, Card, Group, SimpleGrid, Stack, Table, Text, Title } from "@mantine/core"
import { IconInfoCircle } from "@tabler/icons-react"
import PageHeader from "@/components/PageHeader"
import UnblindedTabs from "@/components/randomization/UnblindedTabs"
import { useT } from "@/lib/i18n"
import type { AllocationsProps } from "@/types/randomization"

export default function RandomizationAllocations({ method, tabs, rows, arms, totals, by_stratum, designs }: AllocationsProps) {
  const t = useT()
  const armLabel = (code: string) => {
    const a = arms.find((x) => x.code === code)
    return a ? `${a.code} ${a.name}` : code
  }
  return (
    <>
      <PageHeader title={t("randomization.unblinded.title")} description={t("randomization.unblinded.allocations.intro")} />
      <UnblindedTabs tabs={tabs} />
      <Group mb="sm">
        <Badge variant="light" color="gray">
          {method}
        </Badge>
      </Group>
      {rows.length === 0 ? (
        <Alert color="gray" variant="light" icon={<IconInfoCircle size={18} />}>
          {t("randomization.unblinded.allocations.empty")}
        </Alert>
      ) : (
        <Stack>
          {designs > 1 && (
            <Alert color="yellow" variant="light" icon={<IconInfoCircle size={18} />}>
              {t("randomization.unblinded.allocations.designs")}
            </Alert>
          )}
          <SimpleGrid cols={{ base: 1, md: 2 }}>
            <Card withBorder>
              <Title order={3} size="h4" mb="xs">
                {t("randomization.unblinded.allocations.totals")}
              </Title>
              <Table data-testid="arm-totals">
                <Table.Tbody>
                  {arms.map((a) => (
                    <Table.Tr key={a.code}>
                      <Table.Td>{armLabel(a.code)}</Table.Td>
                      <Table.Td className="edc-num" ta="right">
                        {totals[a.code] ?? 0}
                      </Table.Td>
                    </Table.Tr>
                  ))}
                </Table.Tbody>
              </Table>
            </Card>
            <Card withBorder>
              <Title order={3} size="h4" mb="xs">
                {t("randomization.unblinded.allocations.by_stratum")}
              </Title>
              <Table data-testid="stratum-totals">
                <Table.Thead>
                  <Table.Tr>
                    <Table.Th>{t("randomization.unblinded.allocations.columns.stratum")}</Table.Th>
                    {arms.map((a) => (
                      <Table.Th key={a.code} ta="right">
                        {a.code}
                      </Table.Th>
                    ))}
                    <Table.Th ta="right">{t("randomization.unblinded.allocations.columns.total")}</Table.Th>
                  </Table.Tr>
                </Table.Thead>
                <Table.Tbody>
                  {by_stratum.map((s) => (
                    <Table.Tr key={s.stratum}>
                      <Table.Td>
                        <Text size="xs" ff="monospace">
                          {s.stratum}
                        </Text>
                      </Table.Td>
                      {arms.map((a) => (
                        <Table.Td key={a.code} className="edc-num" ta="right">
                          {s.counts[a.code] ?? 0}
                        </Table.Td>
                      ))}
                      <Table.Td className="edc-num" ta="right">
                        {s.total}
                      </Table.Td>
                    </Table.Tr>
                  ))}
                </Table.Tbody>
              </Table>
            </Card>
          </SimpleGrid>
          <Card withBorder p={0}>
            <Table striped highlightOnHover data-testid="allocations">
              <Table.Thead>
                <Table.Tr>
                  {(["seq", "allocation_no", "subject_no", "site", "allocated_on", "stratum", "arm"] as const).map((c) => (
                    <Table.Th key={c}>{t(`randomization.unblinded.allocations.columns.${c}`)}</Table.Th>
                  ))}
                  {designs > 1 && <Table.Th>{t("randomization.unblinded.allocations.columns.design")}</Table.Th>}
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {rows.map((r) => (
                  <Table.Tr key={r.seq}>
                    <Table.Td className="edc-num">{r.seq}</Table.Td>
                    <Table.Td className="edc-num">{r.allocation_no}</Table.Td>
                    <Table.Td className="edc-num">{r.subject_no}</Table.Td>
                    <Table.Td className="edc-num">{r.site}</Table.Td>
                    <Table.Td className="edc-num">{r.allocated_on}</Table.Td>
                    <Table.Td>
                      <Text size="xs" ff="monospace">
                        {r.stratum}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      <Badge variant="light" color="orange">
                        {armLabel(r.arm)}
                      </Badge>
                    </Table.Td>
                    {designs > 1 && (
                      <Table.Td>
                        <Text size="xs" ff="monospace">
                          {r.design}
                        </Text>
                      </Table.Td>
                    )}
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Card>
        </Stack>
      )}
    </>
  )
}
