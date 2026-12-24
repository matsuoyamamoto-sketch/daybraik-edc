// 招待の有効化 2: 多要素認証の登録（DS-02 9 章）。登録すると有効になり、ログインした状態になる
import { Stack, Title } from "@mantine/core"
import TotpEnrollForm from "@/components/auth/TotpEnrollForm"
import AuthLayout from "@/layout/AuthLayout"
import { useT } from "@/lib/i18n"
import type { TotpEnrollment } from "@/types/auth"
import PageTitle from "@/components/PageTitle"

export default function InvitationsMfa({ enrollment, urls }: { enrollment: TotpEnrollment; urls: { activate: string } }) {
  const t = useT()
  return (
    <Stack gap="md">
      <PageTitle size="h3">
        {t("identity.invite.accept_title")}
      </PageTitle>
      <Title order={3} size="h4">
        {t("identity.invite.step_mfa")}
      </Title>
      <TotpEnrollForm enrollment={enrollment} url={urls.activate} />
    </Stack>
  )
}

InvitationsMfa.layout = AuthLayout
