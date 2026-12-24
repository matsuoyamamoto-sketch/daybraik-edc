// 多要素認証（TOTP）の登録の手順と確認コードの欄（DS-02 5.1）。ログインの後の再登録と招待の有効化で使う
import { useForm } from "@inertiajs/react"
import { Box, Button, Code, List, Stack, Text, TextInput } from "@mantine/core"
import type { FormEvent } from "react"
import { useT } from "@/lib/i18n"
import type { TotpEnrollment } from "@/types/auth"

export default function TotpEnrollForm({ enrollment, url }: { enrollment: TotpEnrollment; url: string }) {
  const t = useT()
  const form = useForm({ code: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(url, { preserveState: true, onFinish: () => form.reset("code") })
  }

  return (
    <List type="ordered" spacing="md">
      <List.Item>{t("identity.mfa.step_app")}</List.Item>
      <List.Item>
        <Stack gap="xs">
          <Text>{t("identity.mfa.step_scan")}</Text>
          {/* サーバが作った SVG（利用者の文字列を含まない）をそのまま描く */}
          <Box className="edc-totp-qr" data-testid="totp-qr" dangerouslySetInnerHTML={{ __html: enrollment.qr_svg }} />
          <Text size="sm">
            {t("identity.mfa.manual_entry")} <Code data-testid="totp-secret">{enrollment.secret}</Code>
          </Text>
        </Stack>
      </List.Item>
      <List.Item>
        <form onSubmit={submit}>
          <Stack gap="sm">
            <Text>{t("identity.mfa.step_code")}</Text>
            <TextInput
              label={t("identity.otp_code")}
              name="code"
              autoComplete="one-time-code"
              inputMode="numeric"
              pattern="[0-9]{6}"
              maxLength={6}
              required
              value={form.data.code}
              onChange={(e) => form.setData("code", e.currentTarget.value)}
            />
            <Button type="submit" loading={form.processing}>
              {t("identity.mfa.submit_enroll")}
            </Button>
          </Stack>
        </form>
      </List.Item>
    </List>
  )
}
