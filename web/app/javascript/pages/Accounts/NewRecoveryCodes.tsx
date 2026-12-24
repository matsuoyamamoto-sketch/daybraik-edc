// 復旧コードの作り直し（今のパスワードで本人を確かめる。DS-02 5.2）
import { useForm } from "@inertiajs/react"
import { Button, Card, Stack, Text } from "@mantine/core"
import type { FormEvent } from "react"
import { useT } from "@/lib/i18n"
import PageTitle from "@/components/PageTitle"
import PasswordField from "@/components/PasswordField"

export default function AccountsNewRecoveryCodes({ urls }: { urls: { create: string } }) {
  const t = useT()
  const form = useForm({ current_password: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(urls.create, { preserveState: true, onFinish: () => form.reset() })
  }

  return (
    <Stack gap="md" maw={520}>
      <PageTitle>{t("identity.mfa.regenerate_title")}</PageTitle>
      <Card withBorder padding="lg">
        <form onSubmit={submit}>
          <Stack gap="md">
            <Text>{t("identity.mfa.regenerate_intro")}</Text>
            <PasswordField
              label={t("identity.password.current")}
              name="current_password"
              autoComplete="current-password"
              required
              maxLength={64}
              value={form.data.current_password}
              onChange={(e) => form.setData("current_password", e.currentTarget.value)}
            />
            <Button type="submit" loading={form.processing}>
              {t("identity.mfa.regenerate_submit")}
            </Button>
          </Stack>
        </form>
      </Card>
    </Stack>
  )
}
