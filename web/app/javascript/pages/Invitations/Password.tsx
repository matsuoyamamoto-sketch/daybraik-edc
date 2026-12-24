// 招待の有効化 1: パスワードを決める（DS-02 9 章）
import { useForm } from "@inertiajs/react"
import { Button, Stack, Text, Title } from "@mantine/core"
import type { FormEvent } from "react"
import NewPasswordFields from "@/components/auth/NewPasswordFields"
import AuthLayout from "@/layout/AuthLayout"
import { useT } from "@/lib/i18n"
import type { PasswordRules } from "@/types/auth"
import PageTitle from "@/components/PageTitle"

type Props = { user: { name: string; login: string }; password_rules: PasswordRules; urls: { password: string } }

export default function InvitationsPassword({ user, password_rules, urls }: Props) {
  const t = useT()
  const form = useForm({ password: "", password_confirmation: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(urls.password, { preserveState: true, onFinish: () => form.reset() })
  }

  return (
    <form onSubmit={submit}>
      <Stack gap="md">
        <PageTitle size="h3">
          {t("identity.invite.accept_title")}
        </PageTitle>
        <Text>{t("identity.invite.accept_intro", { name: user.name, login: user.login })}</Text>
        <Title order={3} size="h4">
          {t("identity.invite.step_password")}
        </Title>
        <NewPasswordFields
          rules={password_rules}
          password={form.data.password}
          confirmation={form.data.password_confirmation}
          onPassword={(v) => form.setData("password", v)}
          onConfirmation={(v) => form.setData("password_confirmation", v)}
        />
        <Button type="submit" loading={form.processing} fullWidth>
          {t("identity.invite.password_submit")}
        </Button>
      </Stack>
    </form>
  )
}

InvitationsPassword.layout = AuthLayout
