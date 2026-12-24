// 試験の施設の個別の追加（DS-04 8 章。site.manage）。一括と同じ照合で、準備中で追加する。変更理由は求めない（2026-12-16）。
// 施設番号は 3 桁の自動の連番、医療機関コードを空にすると S で始まる番号を自動で付ける（2026-12-16 のユーザーの決定）。
// 医療機関の辞書があれば、施設名の欄で候補を出し、選ぶと施設名・英語名・医療機関コードを入れる（DS-04 21.3。2026-12-18）
import { Link, useForm } from "@inertiajs/react"
import { Anchor, Button, Card, Checkbox, Group, SimpleGrid, Stack, Text, TextInput } from "@mantine/core"
import type { ChangeEvent, FormEvent } from "react"
import InstitutionNameInput, { type Institution } from "@/components/InstitutionNameInput"
import InstitutionSources, { type InstitutionSource } from "@/components/InstitutionSources"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"
import { SITE_CHECKS } from "./Index"

type Props = {
  study: { id: number; oid: string }
  defaults: { timezone: string }
  next_site_code: string
  directory: { code_as_of: string; name_en_as_of: string | null; sources: InstitutionSource[] } | null
  urls: { create: string; list: string; institutions: string }
}
type Field = "institution_code" | "name_ja" | "name_en" | "timezone"

export default function StudySitesNew({ study, defaults, next_site_code, directory, urls }: Props) {
  const t = useT()
  const form = useForm({
    institution_code: "",
    name_ja: "",
    name_en: "",
    irb_approved: false,
    head_approved: false,
    contract_signed: false,
    timezone: defaults.timezone,
  })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(urls.create, { preserveState: true })
  }
  // 辞書の候補を選ぶと 3 つの欄をそろえて入れる（英語名のない医療機関では英語名を空にする。前に選んだ医療機関の英語名を残さない）
  const pick = (item: Institution) =>
    form.setData((data) => ({ ...data, name_ja: item.name_ja, name_en: item.name_en ?? "", institution_code: item.code }))
  const field = (name: Field) => ({
    value: form.data[name],
    onChange: (e: ChangeEvent<HTMLInputElement>) => form.setData(name, e.currentTarget.value),
  })
  return (
    <Stack gap="md" maw={760}>
      <PageHeader title={t("sites.add.title", { oid: study.oid })} description={t("sites.add.intro")} />
      <Anchor component={Link} href={urls.list} size="sm">
        {t("sites.back_to_list")}
      </Anchor>
      <Card withBorder padding="lg">
        <form onSubmit={submit}>
          <Stack gap="md">
            <Text size="sm" c="dimmed" data-testid="next-site-code">
              {t("sites.add.site_code_auto", { code: next_site_code })}
            </Text>
            <SimpleGrid cols={{ base: 1, sm: 2 }}>
              <InstitutionNameInput
                label={t("sites.fields.name_ja")}
                required
                maxLength={200}
                value={form.data.name_ja}
                onChange={(v) => form.setData("name_ja", v)}
                onPick={pick}
                url={directory ? urls.institutions : null}
                description={directory ? t("institutions.search.hint", { as_of: directory.code_as_of }) : undefined}
              />
              <TextInput label={t("sites.fields.name_en")} maxLength={200} {...field("name_en")} />
              <TextInput
                label={t("sites.fields.institution_code")}
                description={t("sites.add.institution_hint")}
                maxLength={20}
                {...field("institution_code")}
              />
            </SimpleGrid>
            <Group gap="xl">
              {SITE_CHECKS.map((c) => (
                <Checkbox
                  key={c}
                  label={t(`sites.fields.${c}`)}
                  checked={form.data[c]}
                  onChange={(e) => form.setData(c, e.currentTarget.checked)}
                />
              ))}
            </Group>
            <TextInput label={t("sites.fields.timezone")} required maxLength={64} maw={360} {...field("timezone")} />
            <div>
              <Button type="submit" loading={form.processing}>
                {t("sites.add.submit")}
              </Button>
            </div>
          </Stack>
        </form>
      </Card>
      {directory && <InstitutionSources sources={directory.sources} />}
    </Stack>
  )
}
