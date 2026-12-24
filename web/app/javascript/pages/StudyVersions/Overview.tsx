// 施設に限った付与の人（PI・分担医師・CRC）の「CRF・試験設定」（DS-03 11 章。2026-12-14 のユーザーの決定）: 今使っている版の概要
// （試験の情報・Visit × フォームの表・Visit の許容範囲）と、CRF 見本（空の CRF）だけ。spec のほかの中身（フォームの項目・
// コードリスト・チェック・割付の設定・SDV の対象）、版の一覧、CRF 仕様書・aCRF・spec YAML は出さない（サーバも渡さない）
import { Alert, Button, Stack, Text } from "@mantine/core"
import { IconFileText } from "@tabler/icons-react"
import { useState } from "react"
import PageHeader from "@/components/PageHeader"
import CrfSampleModal, { type CrfForms } from "@/components/spec/CrfSampleModal"
import SpecOverview from "@/components/spec/SpecOverview"
import { useT } from "@/lib/i18n"
import type { SpecOverviewView } from "@/types/spec_view"

type Props = {
  study: { id: number; oid: string }
  version: { label: string; kind: string } | null
  viewer: SpecOverviewView | null
  urls: { crf_sample: string | null }
  crf_forms: CrfForms
}

export default function StudyVersionsOverview({ study, version, viewer, urls, crf_forms }: Props) {
  const t = useT()
  const [sampleOpen, setSampleOpen] = useState(false)
  if (!version || !viewer || !urls.crf_sample) {
    return (
      <Stack gap="md">
        <PageHeader title={t("study_build.versions.title", { oid: study.oid })} />
        <Alert color="gray" variant="light" data-testid="site-overview-none">
          {t("study_build.site_overview.none")}
        </Alert>
      </Stack>
    )
  }
  return (
    <Stack gap="lg">
      <PageHeader
        title={t("study_build.version.title", { oid: study.oid, label: version.label })}
        actions={
          <Button variant="default" leftSection={<IconFileText size={16} />} onClick={() => setSampleOpen(true)} data-testid="site-crf-sample">
            {t("study_build.site_overview.crf_sample")}
          </Button>
        }
      />
      <Text size="sm" c="dimmed">
        {t("study_build.site_overview.hint", { kind: version.kind })}
      </Text>
      <CrfSampleModal opened={sampleOpen} onClose={() => setSampleOpen(false)} url={urls.crf_sample} forms={crf_forms} />
      <SpecOverview view={viewer} />
    </Stack>
  )
}
