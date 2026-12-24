// ログイン（ID とパスワード。DS-02 6 章）。次の画面は確認コード（又は多要素認証の再登録）
import { Link, useForm } from "@inertiajs/react"
import { Alert, Anchor, Button, Stack, TextInput } from "@mantine/core"
import type { FormEvent } from "react"
import AuthLayout from "@/layout/AuthLayout"
import { useT } from "@/lib/i18n"
import PageTitle from "@/components/PageTitle"
import PasswordField from "@/components/PasswordField"

type Props = { ended_message: string | null; urls: { create: string; forgot: string } }

export default function SessionsNew({ ended_message, urls }: Props) {
  const t = useT()
  const form = useForm({ login: "", password: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(urls.create, { preserveState: true, onFinish: () => form.reset("password") })
  }

  return (
    <form onSubmit={submit}>
      <Stack gap="md">
        <PageTitle size="h3">
          {t("identity.login_title")}
        </PageTitle>
        {ended_message && (
          <Alert color="blue" variant="light" role="status">
            {ended_message}
          </Alert>
        )}
        <TextInput
          label={t("identity.login_id")}
          name="login"
          autoComplete="username"
          required
          autoFocus
          maxLength={64}
          value={form.data.login}
          onChange={(e) => form.setData("login", e.currentTarget.value)}
        />
        <PasswordField
          label={t("identity.password.label")}
          name="password"
          autoComplete="current-password"
          required
          maxLength={64}
          value={form.data.password}
          onChange={(e) => form.setData("password", e.currentTarget.value)}
        />
        <Button type="submit" loading={form.processing} fullWidth>
          {t("identity.submit_login")}
        </Button>
        <Anchor component={Link} href={urls.forgot} size="sm">
          {t("identity.reset.forgot_link")}
        </Anchor>
      </Stack>
    </form>
  )
}

SessionsNew.layout = AuthLayout
