// spec YAML の取り込み ②差分と検査の結果の確認 → 適用（DS-03 4.1、6 章、7 章）。適用はサーバが同じ入力から計算し直し、
// 確かめた plan_digest と同じときだけ行う。差分を警告より上に出し、警告は今回の取り込みで増えたものだけを開いて出す（前の改訂からある
// 警告は閉じてまとめる。情報は出さない。2026-12-12 のユーザーの選択）
import { Link, useForm } from "@inertiajs/react"
import { Alert, Anchor, Button, Card, Stack, Text, Title } from "@mantine/core"
import type { FormEvent } from "react"
import ChangesTable, { type ChangeRow } from "@/components/ChangesTable"
import InfoTable, { type InfoRow } from "@/components/InfoTable"
import MessageList, { type SpecMessage } from "@/components/MessageList"
import PageHeader from "@/components/PageHeader"
import WarningGroups, { type WarningGroupsData } from "@/components/WarningGroups"
import { useT } from "@/lib/i18n"

type Props = {
  study: { id: number; oid: string }
  plan: {
    base: string
    published_base: string
    change_reason: string
    counts: string | null
    unreviewed: number | null
    errors: SpecMessage[]
    warnings: WarningGroupsData
    summary: string
    changes: ChangeRow[]
    applicable: boolean
    revision_label: string
  }
  form: { spec_yaml_b64: string; base_revision: string | null; change_reason: string; source_documents: string; plan_digest: string }
  urls: { apply: string; back: string }
}

export default function SpecImportsPlan({ study, plan, form: input, urls }: Props) {
  const t = useT()
  const form = useForm({ ...input, base_revision: input.base_revision ?? "" })
  const apply = (e: FormEvent) => {
    e.preventDefault()
    form.post(urls.apply)
  }
  const rows: InfoRow[] = [
    { label: t("study_build.import.base_label"), value: plan.base },
    { label: t("study_build.import.published_base"), value: plan.published_base },
    { label: t("study_build.versions.change_reason"), value: <Text style={{ whiteSpace: "pre-wrap" }}>{plan.change_reason}</Text> },
  ]
  if (plan.counts !== null) rows.push({ label: t("study_build.import.counts"), value: plan.counts })
  if (plan.unreviewed !== null) rows.push({ label: t("study_build.import.unreviewed"), value: String(plan.unreviewed) })

  return (
    <Stack gap="lg">
      <PageHeader title={t("study_build.import.plan_title", { oid: study.oid })} />
      <Card withBorder padding="lg" maw={960}>
        <InfoTable rows={rows} labelWidth={200} />
      </Card>
      <MessageList tone="error" title={t("study_build.import.errors", { count: plan.errors.length })} messages={plan.errors} />
      <Card withBorder padding="lg">
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("study_build.import.changes", { count: plan.changes.length })}
          </Title>
          {plan.summary && <Text size="sm">{plan.summary}</Text>}
          <ChangesTable rows={plan.changes} />
        </Stack>
      </Card>
      <WarningGroups warnings={plan.warnings} />
      {plan.applicable ? (
        <Card withBorder padding="lg" maw={960}>
          <form onSubmit={apply}>
            <Stack gap="sm" align="flex-start">
              <Text>{t("study_build.import.apply_confirm", { label: plan.revision_label })}</Text>
              <Button type="submit" loading={form.processing} data-testid="apply">
                {t("study_build.import.apply")}
              </Button>
            </Stack>
          </form>
        </Card>
      ) : (
        <Alert color="red" variant="light">
          {t("study_build.import.not_applicable")}
        </Alert>
      )}
      <Anchor component={Link} href={urls.back} size="sm">
        {t("study_build.import.back")}
      </Anchor>
    </Stack>
  )
}
