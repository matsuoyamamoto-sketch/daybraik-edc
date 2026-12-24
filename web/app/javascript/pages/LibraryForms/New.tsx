// CRF ライブラリへの登録（DS-03 10 章。全体の library.manage）。フォーム 1 つ分の spec YAML の断片を送る
import { Link, useForm } from "@inertiajs/react"
import { Anchor, Button, Card, FileInput, Stack, Textarea } from "@mantine/core"
import { IconFileCode } from "@tabler/icons-react"
import type { FormEvent } from "react"
import MessageList, { type SpecMessage } from "@/components/MessageList"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"

type Props = { spec_errors: SpecMessage[]; urls: { create: string; index: string } }

export default function LibraryFormsNew({ spec_errors, urls }: Props) {
  const t = useT()
  const form = useForm({ fragment_file: null as File | null, fragment_yaml: "", description: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(urls.create, { preserveState: true })
  }
  return (
    <Stack gap="md" maw={960}>
      <PageHeader title={t("library.new_title")} description={t("library.new_intro")} />
      <MessageList tone="error" title={t("library.register.invalid_fragment")} messages={spec_errors} />
      <Card withBorder padding="lg">
        <form onSubmit={submit}>
          <Stack gap="md">
            <FileInput
              label={t("library.file")}
              accept=".yaml,.yml"
              clearable
              leftSection={<IconFileCode size={16} />}
              value={form.data.fragment_file}
              onChange={(f) => form.setData("fragment_file", f)}
              maw={480}
            />
            <Textarea
              label={t("library.paste")}
              autosize
              minRows={10}
              maxRows={28}
              spellCheck={false}
              styles={{ input: { fontFamily: "var(--mantine-font-family-monospace)", fontSize: 13 } }}
              value={form.data.fragment_yaml}
              onChange={(e) => form.setData("fragment_yaml", e.currentTarget.value)}
            />
            <Textarea
              label={t("library.description")}
              maxLength={2000}
              autosize
              minRows={2}
              value={form.data.description}
              onChange={(e) => form.setData("description", e.currentTarget.value)}
            />
            <div>
              <Button type="submit" loading={form.processing}>
                {t("library.register_submit")}
              </Button>
            </div>
          </Stack>
        </form>
      </Card>
      <Anchor component={Link} href={urls.index} size="sm">
        {t("library.back")}
      </Anchor>
    </Stack>
  )
}
