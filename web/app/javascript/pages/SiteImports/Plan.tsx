// 施設の一括取り込み ②差分・エラー・警告・件数の確認 → 適用（DS-04 6 章）。変更理由は登録再開・終了・中止・中止から戻すの行が
// あるときだけ（2026-12-16）。ファイルは保存しない。
// 読んだ行は署名付きの値（token。30 分で期限切れ）で画面に持たせ、適用のときにサーバが plan を計算し直して確かめる。
// 施設一覧の入力の形（info が null。2026-12-16）も同じ画面を使う。戻るはブラウザの戻ると同じで、一覧の入力が残る
import { Link, useForm } from "@inertiajs/react"
import { Alert, Anchor, Button, Card, Code, Stack, Text, Textarea } from "@mantine/core"
import type { FormEvent } from "react"
import InfoTable from "@/components/InfoTable"
import PageHeader from "@/components/PageHeader"
import SitePlanView, { type SitePlan } from "@/components/SitePlanView"
import { useT } from "@/lib/i18n"

type Props = {
  study: { id: number; oid: string }
  info: { file_name: string; sha256: string } | null
  plan: SitePlan
  applicable: boolean
  reason_required: boolean
  token: string
  plan_digest: string
  urls: { apply: string; back: string }
}

export default function SiteImportsPlan({ study, info, plan, applicable, reason_required, token, plan_digest, urls }: Props) {
  const t = useT()
  const form = useForm({ change_reason: "" })
  const list = info === null
  const apply = (e: FormEvent) => {
    e.preventDefault()
    form.transform((d) => ({ ...d, token, plan_digest }))
    // 一覧の入力の形は、失敗の画面が確かめの画面と入れ替わる（戻る 1 回で一覧に戻る）
    form.post(urls.apply, { preserveState: true, replace: list })
  }
  return (
    <Stack gap="lg">
      <PageHeader
        title={list ? t("sites.list_edit.plan_title", { oid: study.oid }) : t("sites.import.plan_title", { oid: study.oid })}
      />
      {info && (
        <Card withBorder padding="lg" maw={960}>
          <InfoTable
            rows={[
              { label: t("sites.import.file"), value: info.file_name },
              { label: "SHA-256", value: <Code>{info.sha256}</Code> },
            ]}
          />
        </Card>
      )}
      <Card withBorder padding="lg">
        <SitePlanView plan={plan} />
      </Card>
      {applicable ? (
        <Card withBorder padding="lg" maw={960}>
          <form onSubmit={apply}>
            <Stack gap="sm">
              {reason_required && (
                <Textarea
                  label={t("sites.import.change_reason")}
                  description={t("sites.import.change_reason_hint")}
                  required
                  minLength={5}
                  maxLength={1000}
                  autosize
                  minRows={3}
                  value={form.data.change_reason}
                  onChange={(e) => form.setData("change_reason", e.currentTarget.value)}
                />
              )}
              <Text size="sm">{t("sites.import.apply_confirm")}</Text>
              <div>
                <Button type="submit" loading={form.processing}>
                  {t("sites.import.apply")}
                </Button>
              </div>
            </Stack>
          </form>
        </Card>
      ) : (
        <Alert color="red" variant="light">
          {list ? t("sites.list_edit.not_applicable") : t("sites.import.not_applicable")}
        </Alert>
      )}
      {list ? (
        <Anchor component="button" type="button" size="sm" onClick={() => window.history.back()}>
          {t("sites.list_edit.back")}
        </Anchor>
      ) : (
        <Anchor component={Link} href={urls.back} size="sm">
          {t("sites.import.back")}
        </Anchor>
      )}
    </Stack>
  )
}
