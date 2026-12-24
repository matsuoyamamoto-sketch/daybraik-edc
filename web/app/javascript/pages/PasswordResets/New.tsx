// パスワードの再設定の依頼（DS-02 4.2）。登録の有無は画面で分からない（同じお知らせを出す）
import { Link, useForm } from "@inertiajs/react"
import { Anchor, Button, Stack, Text, TextInput } from "@mantine/core"
import type { FormEvent } from "react"
import AuthLayout from "@/layout/AuthLayout"
import { useT } from "@/lib/i18n"
import PageTitle from "@/components/PageTitle"

export default function PasswordResetsNew({ urls }: { urls: { create: string; login: string } }) {
  const t = useT()
  const form = useForm({ identifier: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(urls.create)
  }

  return (
    <form onSubmit={submit}>
      <Stack gap="md">
        <PageTitle size="h3">
          {t("identity.reset.title")}
        </PageTitle>
        <Text>{t("identity.reset.intro")}</Text>
        <TextInput
          label={t("identity.reset.identifier")}
          name="identifier"
          autoComplete="username"
          required
          autoFocus
          maxLength={254}
          value={form.data.identifier}
          onChange={(e) => form.setData("identifier", e.currentTarget.value)}
        />
        <Button type="submit" loading={form.processing} fullWidth>
          {t("identity.reset.request_submit")}
        </Button>
        <Anchor component={Link} href={urls.login} size="sm">
          {t("identity.login_title")}
        </Anchor>
      </Stack>
    </form>
  )
}

PasswordResetsNew.layout = AuthLayout
