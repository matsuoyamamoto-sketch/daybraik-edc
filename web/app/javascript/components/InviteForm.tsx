// 利用者の招待の欄（DS-02 9 章）。試験の利用者の画面（試験のロールと施設）と、利用者の管理の画面（管理者権限。チェックボックスで
// いっぺんに複数を選び、理由が必須。2026-12-14。選ばずに招待だけもできる。2026-12-23）で使う。メールアドレスがログイン ID になり、本人確認の方法を記録する
import { useForm } from "@inertiajs/react"
import { Button, Card, Checkbox, Fieldset, Group, Select, SimpleGrid, Stack, Text, TextInput, Title } from "@mantine/core"
import type { ChangeEvent, FormEvent } from "react"
import { useT } from "@/lib/i18n"

export type Option = { value: string; label: string }

type Props = {
  url: string
  title: string
  intro: string
  roles: Option[]
  // 試験の招待だけ（施設単位のロールは施設を指定する）。渡さなければ施設の欄を出さない
  sites?: Option[]
  // 施設を限った利用者の管理（標準では PI）: 「（全施設）」を出さず、施設が 1 つなら初めから入れておく
  siteLimited?: boolean
  locales: Option[]
  verificationMethods: Option[]
  reasonRequired?: boolean
  // 管理者権限の招待: ロールをチェックボックスでいっぺんに複数選ぶ（role_ids で送る）
  multipleRoles?: boolean
}

export default function InviteForm({ url, title, intro, roles, sites, siteLimited = false, locales, verificationMethods, reasonRequired = false, multipleRoles = false }: Props) {
  const t = useT()
  const form = useForm({
    email: "",
    name_ja: "",
    name_en: "",
    locale: "ja",
    role_id: roles[0]?.value ?? "",
    role_ids: [] as string[],
    site_id: siteLimited && sites?.length === 1 ? sites[0].value : "",
    verification_method: "",
    verification_note: "",
    reason: "",
  })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    // 管理者権限の招待は選んだロールの一覧だけを送り、施設を送らない。試験の招待はロールを 1 つ
    form.transform(({ site_id, role_id, role_ids, ...rest }) =>
      multipleRoles ? { ...rest, role_ids } : { ...rest, role_id, ...(sites ? { site_id } : {}) },
    )
    form.post(url, { preserveState: true, preserveScroll: true, onSuccess: () => form.reset() })
  }
  const text = (name: "email" | "name_ja" | "name_en" | "verification_note" | "reason", max: number, required = false) => ({
    name,
    required,
    maxLength: max,
    value: form.data[name],
    onChange: (e: ChangeEvent<HTMLInputElement>) => form.setData(name, e.currentTarget.value),
  })

  return (
    <Card withBorder padding="lg" maw={760}>
      <form onSubmit={submit}>
        <Stack gap="md">
          <Title order={3} size="h4">
            {title}
          </Title>
          <Text size="sm" c="dimmed">
            {intro}
          </Text>
          <TextInput type="email" label={t("members.email")} {...text("email", 64, true)} />
          <SimpleGrid cols={{ base: 1, sm: 2 }}>
            <TextInput label={t("members.name_ja")} {...text("name_ja", 100, true)} />
            <TextInput label={t("members.name_en")} {...text("name_en", 100)} />
          </SimpleGrid>
          <SimpleGrid cols={{ base: 1, sm: multipleRoles ? 2 : sites ? 3 : 2 }}>
            <Select
              label={t("members.locale")}
              data={locales}
              allowDeselect={false}
              value={form.data.locale}
              onChange={(v) => form.setData("locale", v ?? "ja")}
            />
            {!multipleRoles && (
              <Select
                label={t("members.role")}
                data={roles}
                allowDeselect={false}
                value={form.data.role_id}
                onChange={(v) => form.setData("role_id", v ?? "")}
              />
            )}
            {sites && (
              <Select
                label={t("members.site")}
                data={siteLimited ? sites : [{ value: "", label: t("members.all_sites") }, ...sites]}
                allowDeselect={false}
                withAsterisk={siteLimited}
                value={siteLimited ? form.data.site_id || null : form.data.site_id}
                onChange={(v) => form.setData("site_id", v ?? "")}
              />
            )}
          </SimpleGrid>
          {multipleRoles && <RoleCheckboxes description={t("admin.users.invite_roles_hint")} roles={roles} value={form.data.role_ids} onChange={(v) => form.setData("role_ids", v)} />}
          <Fieldset legend={t("members.verification")}>
            <Stack gap="sm">
              <Text size="sm" c="dimmed">
                {t("members.verification_hint")}
              </Text>
              <Select
                aria-label={t("members.verification")}
                data={verificationMethods}
                clearable
                value={form.data.verification_method || null}
                onChange={(v) => form.setData("verification_method", v ?? "")}
              />
              <TextInput label={t("members.verification_note")} {...text("verification_note", 200)} />
            </Stack>
          </Fieldset>
          <TextInput label={t("members.reason")} {...text("reason", 200, reasonRequired)} />
          <div>
            <Button type="submit" loading={form.processing}>
              {t("members.invite_submit")}
            </Button>
          </div>
        </Stack>
      </form>
    </Card>
  )
}

// 管理者権限のチェックボックス（招待の欄と利用者の詳細の「付ける」で使う）
export function RoleCheckboxes({ roles, value, onChange, description }: { roles: Option[]; value: string[]; onChange: (v: string[]) => void; description?: string }) {
  const t = useT()
  return (
    <Checkbox.Group label={t("admin.users.global_role")} description={description} value={value} onChange={onChange} data-testid="global-role-checkboxes">
      <Group gap="md" mt={6}>
        {roles.map((r) => (
          <Checkbox key={r.value} value={r.value} label={r.label} />
        ))}
      </Group>
    </Checkbox.Group>
  )
}
