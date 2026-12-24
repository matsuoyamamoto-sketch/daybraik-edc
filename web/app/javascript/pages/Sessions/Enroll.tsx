// 多要素認証のリセットの後のログイン: TOTP の登録（DS-02 5.3）
import { Stack, Text } from "@mantine/core"
import TotpEnrollForm from "@/components/auth/TotpEnrollForm"
import AuthLayout from "@/layout/AuthLayout"
import { useT } from "@/lib/i18n"
import type { TotpEnrollment } from "@/types/auth"
import PageTitle from "@/components/PageTitle"

export default function SessionsEnroll({ enrollment, urls }: { enrollment: TotpEnrollment; urls: { verify: string } }) {
  const t = useT()
  return (
    <Stack gap="md">
      <PageTitle size="h3">
        {t("identity.mfa.enroll_title")}
      </PageTitle>
      <Text>{t("identity.mfa.reenroll_intro")}</Text>
      <TotpEnrollForm enrollment={enrollment} url={urls.verify} />
    </Stack>
  )
}

SessionsEnroll.layout = AuthLayout
