// 試験の作成（全体の study.create。DS-03 18 章）。DM と LEAD_DM（データマネジメント責任者）をログイン ID で指定する。
// 本番環境のほかでは、UAT 用の施設も作ることを示す（uat_sites。DS-04 3.1）。本番環境では、試験の枠だけを作り定義は UAT から届くこと・
// UAT の試験と同じ OID・区分・盲検化にすることを示す（production。段階 18。2026-12-19）
import { useForm } from "@inertiajs/react"
import { Alert, Button, Card, Fieldset, NumberInput, Select, SimpleGrid, Stack, Text, TextInput } from "@mantine/core"
import type { ChangeEvent, FormEvent } from "react"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"

type Option = { value: string; label: string }
type Props = {
  defaults: { regulatory_category: string; blinding: string; retention_years: number }
  categories: Option[]
  blindings: Option[]
  uat_sites: string | null
  production: string | null
  urls: { create: string }
}

export default function StudiesNew({ defaults, categories, blindings, uat_sites, production, urls }: Props) {
  const t = useT()
  const form = useForm({
    oid: "",
    name_ja: "",
    name_en: "",
    regulatory_category: defaults.regulatory_category,
    blinding: defaults.blinding,
    retention_years: defaults.retention_years as number | string,
    dm_login: "",
    lead_login: "",
    reason: "",
  })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(urls.create, { preserveState: true })
  }
  const text = (name: "oid" | "name_ja" | "name_en" | "dm_login" | "lead_login" | "reason", max: number, required = false) => ({
    name,
    required,
    maxLength: max,
    value: form.data[name],
    onChange: (e: ChangeEvent<HTMLInputElement>) => form.setData(name, e.currentTarget.value),
  })

  return (
    <Stack gap="md" maw={760}>
      <PageHeader title={t("studies.new.title")} description={t("studies.new.intro")} />
      {uat_sites && (
        <Alert color="blue" variant="light" data-testid="uat-sites">
          {uat_sites}
        </Alert>
      )}
      {production && (
        <Alert color="yellow" variant="light" data-testid="production-note">
          {production}
        </Alert>
      )}
      <Card withBorder padding="lg">
        <form onSubmit={submit}>
          <Stack gap="md">
            <TextInput label={t("studies.fields.oid")} description={t("studies.new.oid_hint")} {...text("oid", 20, true)} />
            <SimpleGrid cols={{ base: 1, sm: 2 }}>
              <TextInput label={t("studies.fields.name_ja")} {...text("name_ja", 200, true)} />
              <TextInput label={t("studies.fields.name_en")} {...text("name_en", 200)} />
            </SimpleGrid>
            <SimpleGrid cols={{ base: 1, sm: 3 }}>
              <Select
                label={t("studies.fields.regulatory_category")}
                data={categories}
                allowDeselect={false}
                value={form.data.regulatory_category}
                onChange={(v) => form.setData("regulatory_category", v ?? defaults.regulatory_category)}
              />
              <Select
                label={t("studies.fields.blinding")}
                data={blindings}
                allowDeselect={false}
                value={form.data.blinding}
                onChange={(v) => form.setData("blinding", v ?? defaults.blinding)}
              />
              <NumberInput
                label={t("studies.fields.retention_years")}
                min={1}
                max={25}
                required
                value={form.data.retention_years}
                onChange={(v) => form.setData("retention_years", v)}
              />
            </SimpleGrid>
            <Fieldset legend={t("studies.new.initial_members")}>
              <Stack gap="sm">
                <Text size="sm" c="dimmed">
                  {t("studies.new.initial_members_hint")}
                </Text>
                {/* 見出しが改行しないよう、DM と LEAD_DM の欄は 1 行ずつ縦に並べる（2026-12-16 のユーザーの決定） */}
                <TextInput label={t("studies.fields.dm_login")} {...text("dm_login", 64, true)} />
                <TextInput label={t("studies.fields.lead_login")} {...text("lead_login", 64, true)} />
              </Stack>
            </Fieldset>
            <TextInput label={t("studies.fields.reason")} {...text("reason", 200)} />
            <div>
              <Button type="submit" loading={form.processing}>
                {t("studies.new.submit")}
              </Button>
            </div>
          </Stack>
        </form>
      </Card>
    </Stack>
  )
}
