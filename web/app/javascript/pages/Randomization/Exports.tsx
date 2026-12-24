// 割付（非盲検）の「出力」タブ（DS-12 7.5・決定 9。15-8）: 割付群（施設・症例・割付番号・割付日・層・水準・群）の CSV と
// SAS の読込プログラムを依頼し、自分の割付群の出力をダウンロードする。rand.unblinded_view と export.blinded を持つ人だけ。
// 条件は文字コードだけ（群の名前は spec の日本語の欄のまま。2026-12-17 のユーザーの決定）。盲検の出力の画面には出ない
import { useForm } from "@inertiajs/react"
import { Alert, Button, Card, Checkbox, Group, SegmentedControl, Stack, Text, Title } from "@mantine/core"
import { IconFileExport, IconInfoCircle } from "@tabler/icons-react"
import type { FormEvent } from "react"
import ExportJobsTable from "@/components/ExportJobsTable"
import PageHeader from "@/components/PageHeader"
import UnblindedTabs from "@/components/randomization/UnblindedTabs"
import { useT } from "@/lib/i18n"
import type { RandExportsProps } from "@/types/randomization"

const REQUIRED = "csv"

export default function RandomizationExports({ tabs, formats, encodings, jobs, poll, urls }: RandExportsProps) {
  const t = useT()
  const form = useForm({ formats: [REQUIRED], encoding: encodings[0]?.value ?? "utf8" })

  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(urls.create, { preserveScroll: true })
  }

  return (
    <>
      <PageHeader title={t("randomization.unblinded.title")} description={t("randomization.exports.intro")} />
      <UnblindedTabs tabs={tabs} />
      <Card withBorder mb="lg" component="form" onSubmit={submit} data-testid="rand-export-form">
        <Title order={3} size="h4" mb="sm">
          {t("randomization.exports.new")}
        </Title>
        <Stack gap="sm">
          <Group gap="xl" align="flex-start">
            <Stack gap={4}>
              <Text size="sm" fw={500}>
                {t("exports.format")}
              </Text>
              <Checkbox.Group value={form.data.formats} onChange={(v) => form.setData("formats", v)}>
                <Group gap="md" mt={6}>
                  {formats.map((f) => (
                    <Checkbox
                      key={f.value}
                      value={f.value}
                      label={f.label}
                      disabled={f.value === REQUIRED}
                      data-testid={`rand-export-format-${f.value}`}
                    />
                  ))}
                </Group>
              </Checkbox.Group>
            </Stack>
            <Stack gap={4}>
              <Text size="sm" fw={500}>
                {t("exports.encoding")}
              </Text>
              <SegmentedControl
                data={encodings}
                value={form.data.encoding}
                onChange={(v) => form.setData("encoding", v)}
                data-testid="rand-export-encoding"
              />
            </Stack>
          </Group>
          <Alert color="orange" variant="light" icon={<IconInfoCircle size={18} />} data-testid="rand-export-note">
            {t("randomization.exports.note")}
          </Alert>
          <Group>
            <Button
              type="submit"
              color="orange"
              leftSection={<IconFileExport size={16} />}
              loading={form.processing}
              data-testid="rand-export-submit"
            >
              {t("exports.submit")}
            </Button>
          </Group>
        </Stack>
      </Card>
      <ExportJobsTable jobs={jobs} poll={poll} />
    </>
  )
}
