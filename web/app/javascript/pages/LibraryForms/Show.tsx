// CRF ライブラリのフォームの詳細（DS-03 10 章）。管理者は承認・却下（登録者以外）と使用終了を行う
import { Link, useForm } from "@inertiajs/react"
import { Anchor, Badge, Button, Card, Code, Group, Radio, Stack, Text, TextInput, Title } from "@mantine/core"
import type { FormEvent } from "react"
import InfoTable, { type InfoRow } from "@/components/InfoTable"
import PageHeader from "@/components/PageHeader"
import ReasonForm from "@/components/ReasonForm"
import { useT } from "@/lib/i18n"
import { LIBRARY_COLORS } from "./Index"

type Props = {
  form: {
    label: string
    name: string
    status: string
    status_code: string
    description: string | null
    registered: string
    decided: string | null
    retired: string | null
    sha256: string
  }
  yaml: string
  urls: { index: string; decide: string | null; retire: string | null }
}

function DecideForm({ url }: { url: string }) {
  const t = useT()
  const form = useForm({ decision: "", comment: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(url, { preserveScroll: true, preserveState: true })
  }
  return (
    <form onSubmit={submit}>
      <Stack gap="sm">
        <Text size="sm" c="dimmed">
          {t("library.decide_hint")}
        </Text>
        <Radio.Group value={form.data.decision} onChange={(v) => form.setData("decision", v)} required>
          <Group>
            <Radio value="approve" label={t("library.approve")} />
            <Radio value="reject" label={t("library.reject")} />
          </Group>
        </Radio.Group>
        <TextInput
          label={t("library.comment")}
          maxLength={1000}
          value={form.data.comment}
          onChange={(e) => form.setData("comment", e.currentTarget.value)}
        />
        <div>
          <Button type="submit" loading={form.processing}>
            {t("library.decide_submit")}
          </Button>
        </div>
      </Stack>
    </form>
  )
}

export default function LibraryFormsShow({ form, yaml, urls }: Props) {
  const t = useT()
  const rows: InfoRow[] = [
    { label: t("library.name"), value: form.name },
    {
      label: t("library.status"),
      value: (
        <Badge variant="light" color={LIBRARY_COLORS[form.status_code]}>
          {form.status}
        </Badge>
      ),
    },
    { label: t("library.description"), value: form.description },
    { label: t("library.registered_at"), value: form.registered },
  ]
  if (form.decided) rows.push({ label: t("library.decided_at"), value: form.decided })
  if (form.retired) rows.push({ label: t("library.retired_at"), value: form.retired })
  rows.push({ label: "SHA-256", value: <Code>{form.sha256}</Code> })

  return (
    <Stack gap="lg">
      <PageHeader title={t("library.show_title", { label: form.label })} />
      <Anchor component={Link} href={urls.index} size="sm">
        {t("library.back")}
      </Anchor>
      <Card withBorder padding="lg" maw={960}>
        <InfoTable rows={rows} />
      </Card>
      <Card withBorder padding="lg">
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("library.content")}
          </Title>
          <Code block data-testid="library-yaml">
            {yaml}
          </Code>
        </Stack>
      </Card>
      {urls.decide && (
        <Card withBorder padding="lg" maw={960}>
          <Title order={3} size="h4" mb="sm">
            {t("library.decide_title")}
          </Title>
          <DecideForm url={urls.decide} />
        </Card>
      )}
      {urls.retire && (
        <Card withBorder padding="lg" maw={960}>
          <Title order={3} size="h4" mb="sm">
            {t("library.retire_title")}
          </Title>
          <ReasonForm url={urls.retire} label={t("library.retire_submit")} placeholder={t("library.retire_reason")} minLength={5} color="red" />
        </Card>
      )}
    </Stack>
  )
}
