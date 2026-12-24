// パスワードの再設定: 本人の確認（確認コード又は復旧コード。DS-02 4.2）
import { useForm } from "@inertiajs/react"
import { Button, Stack, Text, TextInput } from "@mantine/core"
import type { FormEvent } from "react"
import AuthLayout from "@/layout/AuthLayout"
import { useT } from "@/lib/i18n"
import PageTitle from "@/components/PageTitle"

export default function PasswordResetsVerify({ urls }: { urls: { verify: string } }) {
  const t = useT()
  const form = useForm({ code: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(urls.verify, { preserveState: true, onFinish: () => form.reset("code") })
  }

  return (
    <form onSubmit={submit}>
      <Stack gap="md">
        <PageTitle size="h3">
          {t("identity.reset.title")}
        </PageTitle>
        <Text>{t("identity.reset.verify_intro")}</Text>
        <TextInput
          label={t("identity.otp_code")}
          name="code"
          autoComplete="one-time-code"
          maxLength={11}
          required
          autoFocus
          value={form.data.code}
          onChange={(e) => form.setData("code", e.currentTarget.value)}
        />
        <Button type="submit" loading={form.processing} fullWidth>
          {t("identity.submit_otp")}
        </Button>
      </Stack>
    </form>
  )
}

PasswordResetsVerify.layout = AuthLayout
