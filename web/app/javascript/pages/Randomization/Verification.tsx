// リプレイ検証の報告（非盲検。DS-09 10.2）: R の出力（群を含みうる）。開いたことはアクセスログに残る
import { Link } from "@inertiajs/react"
import { Anchor, Badge, Card, Code, Group, Stack, Text } from "@mantine/core"
import { IconArrowLeft } from "@tabler/icons-react"
import dayjs from "dayjs"
import PageHeader from "@/components/PageHeader"
import UnblindedTabs from "@/components/randomization/UnblindedTabs"
import { useT } from "@/lib/i18n"
import { RESULT_COLORS } from "@/components/randomization/results"
import type { VerificationProps } from "@/types/randomization"

export default function RandomizationVerification({ tabs, verification: v }: VerificationProps) {
  const t = useT()
  const back = tabs.items.find((i) => i.key === "verifications")?.url ?? "#"
  return (
    <>
      <PageHeader title={t("randomization.verifications.report_title", { at: dayjs(v.run_at).format("YYYY-MM-DD HH:mm") })} />
      <UnblindedTabs tabs={tabs} />
      <Stack>
        <Anchor component={Link} href={back} size="sm">
          <Group gap={4}>
            <IconArrowLeft size={14} />
            {t("randomization.verifications.back")}
          </Group>
        </Anchor>
        <Group gap="sm">
          <Badge color={RESULT_COLORS[v.result]} variant="light">
            {t(`randomization.verify.results.${v.result}`)}
          </Badge>
          <Text size="sm">{t(`randomization.verify.kinds.${v.kind}`)}</Text>
          <Text size="sm">{v.run_by}</Text>
          <Text size="sm">
            {t("randomization.verifications.columns.allocations")}: {v.allocations}
          </Text>
          {v.first_mismatch_seq != null && (
            <Text size="sm" c="red">
              {t("randomization.verifications.columns.first_mismatch_seq")}: {v.first_mismatch_seq}
            </Text>
          )}
        </Group>
        <Card withBorder>
          {v.report ? (
            <Code block data-testid="verify-report" style={{ whiteSpace: "pre-wrap" }}>
              {v.report}
            </Code>
          ) : (
            <Text c="dimmed">{t("randomization.verifications.no_report")}</Text>
          )}
        </Card>
      </Stack>
    </>
  )
}
