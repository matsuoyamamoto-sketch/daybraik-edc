// 復旧コードの表示（一度だけ。DS-02 5.2）。多要素認証の登録・招待の有効化・作り直しの後に出す
import { Link } from "@inertiajs/react"
import { Alert, Button, Code, SimpleGrid, Stack, Text } from "@mantine/core"
import { IconAlertTriangle } from "@tabler/icons-react"
import { useT } from "@/lib/i18n"
import PageTitle from "@/components/PageTitle"

export default function RecoveryCodesBody({ codes, continue_path }: { codes: string[]; continue_path: string }) {
  const t = useT()
  return (
    <Stack gap="md">
      <PageTitle size="h3">
        {t("identity.mfa.codes_title")}
      </PageTitle>
      <Alert color="orange" variant="light" icon={<IconAlertTriangle size={18} />} role="alert">
        {t("identity.mfa.codes_once")}
      </Alert>
      <Text>{t("identity.mfa.codes_usage", { count: codes.length })}</Text>
      <SimpleGrid cols={2} spacing="xs" data-testid="recovery-codes">
        {codes.map((code) => (
          <Code key={code} fz="md" ta="center" p="xs">
            {code}
          </Code>
        ))}
      </SimpleGrid>
      <Button component={Link} href={continue_path}>
        {t("identity.mfa.codes_continue")}
      </Button>
    </Stack>
  )
}
