// spec YAML の取り込み ①入力（DS-03 4.1、11 章）。送ると差分と検査の結果を示す（まだ何も変えない）
import { useForm } from "@inertiajs/react"
import { Button, Card, FileInput, Stack, Text, Textarea } from "@mantine/core"
import { IconFileCode } from "@tabler/icons-react"
import type { FormEvent } from "react"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"

type Props = { study: { id: number; oid: string }; base_label: string; base_revision: number | null; urls: { plan: string } }

export default function SpecImportsNew({ study, base_label, base_revision, urls }: Props) {
  const t = useT()
  const form = useForm({
    spec_file: null as File | null,
    spec_yaml: "",
    change_reason: "",
    source_documents: "",
    base_revision: base_revision === null ? "" : String(base_revision),
  })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(urls.plan, { preserveState: true })
  }
  return (
    <Stack gap="md" maw={960}>
      <PageHeader title={t("study_build.import.title", { oid: study.oid })} description={t("study_build.import.intro")} />
      <Card withBorder padding="lg">
        <form onSubmit={submit}>
          <Stack gap="md">
            <Text size="sm" fw={600} data-testid="import-base">
              {t("study_build.import.base", { label: base_label })}
            </Text>
            <FileInput
              label={t("study_build.import.file")}
              accept=".yaml,.yml"
              clearable
              leftSection={<IconFileCode size={16} />}
              value={form.data.spec_file}
              onChange={(f) => form.setData("spec_file", f)}
              maw={480}
            />
            <Textarea
              label={t("study_build.import.paste")}
              autosize
              minRows={8}
              maxRows={24}
              spellCheck={false}
              styles={{ input: { fontFamily: "var(--mantine-font-family-monospace)", fontSize: 13 } }}
              value={form.data.spec_yaml}
              onChange={(e) => form.setData("spec_yaml", e.currentTarget.value)}
            />
            <Textarea
              label={t("study_build.import.change_reason")}
              required
              minLength={5}
              maxLength={1000}
              autosize
              minRows={2}
              value={form.data.change_reason}
              onChange={(e) => form.setData("change_reason", e.currentTarget.value)}
            />
            <Textarea
              label={t("study_build.import.source_documents")}
              description={t("study_build.import.source_documents_hint")}
              autosize
              minRows={3}
              value={form.data.source_documents}
              onChange={(e) => form.setData("source_documents", e.currentTarget.value)}
            />
            <div>
              <Button type="submit" loading={form.processing}>
                {t("study_build.import.check")}
              </Button>
            </div>
          </Stack>
        </form>
      </Card>
    </Stack>
  )
}
