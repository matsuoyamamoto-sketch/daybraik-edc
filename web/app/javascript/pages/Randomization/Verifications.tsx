// リプレイ検証（非盲検。DS-09 10 章・12 章）: 毎晩・手動の検証の記録（割付数・結果・最初に違った割付順）と、今すぐ検証する。
// 報告（R の出力）は群を含みうるので、この画面（rand.unblinded_view）から開く
import { Link } from "@inertiajs/react"
import { Alert, Badge, Button, Card, Group, Table, Text } from "@mantine/core"
import { IconInfoCircle, IconPlayerPlay } from "@tabler/icons-react"
import dayjs from "dayjs"
import PageHeader from "@/components/PageHeader"
import UnblindedTabs from "@/components/randomization/UnblindedTabs"
import { useSending } from "@/hooks/useSending"
import { useT } from "@/lib/i18n"
import { RESULT_COLORS } from "@/components/randomization/results"
import type { VerificationsProps } from "@/types/randomization"

export default function RandomizationVerifications({ study, method, tabs, verifications, urls }: VerificationsProps) {
  const t = useT()
  const { sending: busy, post } = useSending()
  return (
    <>
      <PageHeader
        title={t("randomization.unblinded.title")}
        description={t("randomization.verifications.intro")}
        actions={
          <Button
            color="orange"
            leftSection={<IconPlayerPlay size={16} />}
            loading={busy}
            onClick={() => post(urls.run, {})}
            data-testid="verify-run"
          >
            {busy ? t("randomization.verifications.running") : t("randomization.verifications.run")}
          </Button>
        }
      />
      <UnblindedTabs tabs={tabs} />
      <Group mb="sm">
        <Badge variant="light" color="gray">
          {method}
        </Badge>
      </Group>
      {verifications.length === 0 ? (
        <Alert color="gray" variant="light" icon={<IconInfoCircle size={18} />}>
          {t("randomization.verifications.empty")}
        </Alert>
      ) : (
        <Card withBorder p={0}>
          <Table striped data-testid="verifications">
            <Table.Thead>
              <Table.Tr>
                {(["run_at", "kind", "run_by", "allocations", "result", "first_mismatch_seq", "report"] as const).map((c) => (
                  <Table.Th key={c}>{t(`randomization.verifications.columns.${c}`)}</Table.Th>
                ))}
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {verifications.map((v) => (
                <Table.Tr key={v.id}>
                  <Table.Td className="edc-num">{dayjs(v.run_at).format("YYYY-MM-DD HH:mm")}</Table.Td>
                  <Table.Td>{t(`randomization.verify.kinds.${v.kind}`)}</Table.Td>
                  <Table.Td>{v.run_by}</Table.Td>
                  <Table.Td className="edc-num">{v.allocations}</Table.Td>
                  <Table.Td>
                    <Badge color={RESULT_COLORS[v.result]} variant="light" data-testid={`verify-result-${v.id}`}>
                      {t(`randomization.verify.results.${v.result}`)}
                    </Badge>
                  </Table.Td>
                  <Table.Td className="edc-num">{v.first_mismatch_seq ?? ""}</Table.Td>
                  <Table.Td>
                    {v.report && (
                      <Text size="sm" component={Link} href={`/studies/${study.id}/randomization/verifications/${v.id}`} c="blue">
                        {t("randomization.verifications.open_report")}
                      </Text>
                    )}
                  </Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        </Card>
      )}
    </>
  )
}
