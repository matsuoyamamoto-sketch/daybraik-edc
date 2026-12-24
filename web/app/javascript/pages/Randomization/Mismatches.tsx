// 層別因子の不一致（DS-09 9 章。ユーザーの決定 17: 一覧と CSV だけ）。割付時の値と今の値が違う症例。割付・割付時の水準は変えない（ITT）。
// 割付が 2 つ以上の試験（群ごと・再割付。DS-09 決定 22・23）は割付の列を足し、群の項目・対象の条件の項目の行は水準の列に割付を出す
import { Link } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Group, Table, Text } from "@mantine/core"
import { IconDownload, IconInfoCircle } from "@tabler/icons-react"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"
import type { MismatchesProps } from "@/types/randomization"

const COLUMNS = ["site", "subject_no", "allocation_no", "rand_id", "item", "rand_value", "rand_level", "current_value", "current_level", "level_changed"] as const

export default function RandomizationMismatches({ method, cohorts, stages, multi, rows, urls }: MismatchesProps) {
  const t = useT()
  const columns = COLUMNS.filter((c) => multi || c !== "rand_id")
  return (
    <>
      <PageHeader
        title={t("randomization.mismatches.title")}
        description={t("randomization.mismatches.intro")}
        actions={
          // CSV はファイルの取り出し（Inertia の画面の移動にしない）。版の一覧の「CSV で出力」と同じ形（2026-12-14 のユーザーの要望）
          <Button component="a" href={urls.csv} variant="default" leftSection={<IconDownload size={16} />} data-testid="mismatches-csv">
            {t("randomization.mismatches.download")}
          </Button>
        }
      />
      {method && (
        <Group mb="sm">
          <Badge variant="light" color="gray">
            {method}
          </Badge>
        </Group>
      )}
      {cohorts && (
        <Text size="sm" c="dimmed" mb="sm" data-testid="mismatches-cohort-note">
          {t("randomization.mismatches.intro_cohort")}
        </Text>
      )}
      {stages && (
        <Text size="sm" c="dimmed" mb="sm" data-testid="mismatches-stage-note">
          {t("randomization.mismatches.intro_stage")}
        </Text>
      )}
      {rows.length === 0 ? (
        <Alert color="gray" variant="light" icon={<IconInfoCircle size={18} />} data-testid="mismatches-empty">
          {t("randomization.mismatches.empty")}
        </Alert>
      ) : (
        <Card withBorder p={0}>
          <Table striped highlightOnHover className="edc-badge-full" data-testid="mismatches">
            <Table.Thead>
              <Table.Tr>
                {columns.map((c) => (
                  <Table.Th key={c}>{t(`randomization.mismatches.columns.${c}`)}</Table.Th>
                ))}
                <Table.Th />
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {rows.map((r) => (
                <Table.Tr key={`${r.allocation_no}-${r.item}`}>
                  <Table.Td className="edc-num">{r.site}</Table.Td>
                  <Table.Td className="edc-num">
                    <Anchor component={Link} href={r.subject_href} size="sm">
                      {r.subject_no}
                    </Anchor>
                  </Table.Td>
                  <Table.Td className="edc-num">{r.allocation_no}</Table.Td>
                  {multi && <Table.Td className="edc-num">{r.rand_id}</Table.Td>}
                  <Table.Td>
                    <Text size="sm">{r.item_label}</Text>
                    <Text size="xs" c="dimmed">
                      {r.item}
                    </Text>
                  </Table.Td>
                  <Table.Td className="edc-num">{r.rand_value ?? "-"}</Table.Td>
                  <Table.Td className="edc-num">{r.rand_level ?? "-"}</Table.Td>
                  <Table.Td className="edc-num">{r.current_value ?? "-"}</Table.Td>
                  <Table.Td className="edc-num">{r.current_level ?? "-"}</Table.Td>
                  <Table.Td>
                    <Badge variant="light" color={r.level_changed ? "red" : "gray"}>
                      {r.cohort
                        ? t(r.level_changed ? "randomization.mismatches.rand_changed" : "randomization.mismatches.rand_same")
                        : t(r.level_changed ? "randomization.mismatches.level_changed" : "randomization.mismatches.level_same")}
                    </Badge>
                  </Table.Td>
                  <Table.Td>
                    {r.form_href && (
                      <Anchor component={Link} href={r.form_href} size="sm">
                        {t("randomization.mismatches.open_form")}
                      </Anchor>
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
