// 施設の一括取り込み ①テンプレートとファイルの選択（DS-04 6 章。site.manage）。読めないファイルはエラーの一覧を示す
import { Link, useForm } from "@inertiajs/react"
import { Anchor, Button, Card, FileInput, Group, List, Stack } from "@mantine/core"
import { IconDownload, IconFileSpreadsheet } from "@tabler/icons-react"
import type { FormEvent } from "react"
import MessageList, { type SpecMessage } from "@/components/MessageList"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"

type Props = {
  study: { id: number; oid: string }
  rules: string[]
  file_errors: SpecMessage[]
  urls: { plan: string; template_csv: string; template_xlsx: string; export_xlsx: string; list: string }
}

export default function SiteImportsNew({ study, rules, file_errors, urls }: Props) {
  const t = useT()
  const form = useForm({ site_file: null as File | null })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(urls.plan, { preserveState: true })
  }
  return (
    <Stack gap="md" maw={960}>
      <PageHeader title={t("sites.import.title", { oid: study.oid })} description={t("sites.import.intro")} />
      <Anchor component={Link} href={urls.list} size="sm">
        {t("sites.back_to_list")}
      </Anchor>
      <Group gap="xs">
        {/* テンプレート・書き出しはファイル（Inertia の画面の移動にしない） */}
        {[
          [urls.template_csv, t("sites.import.template_csv")],
          [urls.template_xlsx, t("sites.import.template_xlsx")],
          [urls.export_xlsx, t("sites.index.export_xlsx")],
        ].map(([href, label]) => (
          <Button key={href} component="a" href={href} size="xs" variant="default" leftSection={<IconDownload size={14} />}>
            {label}
          </Button>
        ))}
      </Group>
      <List size="sm" c="dimmed" spacing={4}>
        {rules.map((rule) => (
          <List.Item key={rule}>{rule}</List.Item>
        ))}
      </List>
      <MessageList tone="error" title={t("sites.plan.errors_title", { count: file_errors.length })} messages={file_errors} />
      <Card withBorder padding="lg">
        <form onSubmit={submit}>
          <Stack gap="md">
            <FileInput
              label={t("sites.import.file")}
              accept=".csv,.xlsx"
              required
              clearable
              leftSection={<IconFileSpreadsheet size={16} />}
              value={form.data.site_file}
              onChange={(f) => form.setData("site_file", f)}
              maw={480}
            />
            <div>
              <Button type="submit" loading={form.processing}>
                {t("sites.import.check")}
              </Button>
            </div>
          </Stack>
        </form>
      </Card>
    </Stack>
  )
}
