// パスワードの再設定: 新しいパスワード（DS-02 4.2）
import { useForm } from "@inertiajs/react"
import { Button, Stack } from "@mantine/core"
import type { FormEvent } from "react"
import NewPasswordFields from "@/components/auth/NewPasswordFields"
import AuthLayout from "@/layout/AuthLayout"
import { useT } from "@/lib/i18n"
import type { PasswordRules } from "@/types/auth"
import PageTitle from "@/components/PageTitle"

export default function PasswordResetsEdit({ password_rules, urls }: { password_rules: PasswordRules; urls: { update: string } }) {
  const t = useT()
  const form = useForm({ password: "", password_confirmation: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.patch(urls.update, { preserveState: true, onFinish: () => form.reset() })
  }

  return (
    <form onSubmit={submit}>
      <Stack gap="md">
        <PageTitle size="h3">
          {t("identity.reset.title")}
        </PageTitle>
        <NewPasswordFields
          rules={password_rules}
          password={form.data.password}
          confirmation={form.data.password_confirmation}
          onPassword={(v) => form.setData("password", v)}
          onConfirmation={(v) => form.setData("password_confirmation", v)}
        />
        <Button type="submit" loading={form.processing} fullWidth>
          {t("identity.reset.submit")}
        </Button>
      </Stack>
    </form>
  )
}

PasswordResetsEdit.layout = AuthLayout
