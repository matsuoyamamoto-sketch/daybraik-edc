// パスワードの変更（DS-02 4 章）。期限が切れていれば、ほかの画面はこの画面へ戻される
import { useForm } from "@inertiajs/react"
import { Alert, Button, Card, Stack } from "@mantine/core"
import { IconAlertTriangle } from "@tabler/icons-react"
import type { FormEvent } from "react"
import NewPasswordFields from "@/components/auth/NewPasswordFields"
import { useT } from "@/lib/i18n"
import type { PasswordRules } from "@/types/auth"
import PageTitle from "@/components/PageTitle"
import PasswordField from "@/components/PasswordField"

type Props = { expired: boolean; password_rules: PasswordRules; urls: { update: string } }

export default function PasswordsEdit({ expired, password_rules, urls }: Props) {
  const t = useT()
  const form = useForm({ current_password: "", password: "", password_confirmation: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.patch(urls.update, { preserveState: true, onFinish: () => form.reset() })
  }

  return (
    <Stack gap="md" maw={520}>
      <PageTitle>{t("identity.password.change_title")}</PageTitle>
      {expired && (
        <Alert color="red" variant="light" icon={<IconAlertTriangle size={18} />} role="alert">
          {t("identity.password.expired")}
        </Alert>
      )}
      <Card withBorder padding="lg">
        <form onSubmit={submit}>
          <Stack gap="md">
            <PasswordField
              label={t("identity.password.current")}
              name="current_password"
              autoComplete="current-password"
              required
              maxLength={64}
              value={form.data.current_password}
              onChange={(e) => form.setData("current_password", e.currentTarget.value)}
            />
            <NewPasswordFields
              rules={password_rules}
              password={form.data.password}
              confirmation={form.data.password_confirmation}
              onPassword={(v) => form.setData("password", v)}
              onConfirmation={(v) => form.setData("password_confirmation", v)}
            />
            <Button type="submit" loading={form.processing}>
              {t("identity.password.change_submit")}
            </Button>
          </Stack>
        </form>
      </Card>
    </Stack>
  )
}
