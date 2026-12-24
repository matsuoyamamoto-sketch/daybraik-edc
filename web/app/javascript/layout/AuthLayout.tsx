// ログイン前の画面の枠（2026-12-08 のユーザーの決定: 中央のカード）。ログイン・確認コード・パスワードの再設定・招待の有効化・
// Claude Code の接続の同意で使う。上にネイビーの帯（マーク・アプリ名・環境の印）、中央に文字入りのロゴと白いカード。サイドバーと無操作の時計は出さない。
// 画面の部品で Page.layout = AuthLayout と書く
import { Box, Card, Container, Group, Stack, Text } from "@mantine/core"
import { usePage } from "@inertiajs/react"
import type { ReactNode } from "react"
import { BrandLogo, BrandMark } from "@/components/Brand"
import EnvironmentBadge from "@/components/EnvironmentBadge"
import FlashAlerts from "@/components/FlashAlerts"
import SoftwareInfo from "@/components/SoftwareInfo"
import { useT } from "@/lib/i18n"
import { NAVY, PAGE_BACKGROUND } from "@/theme"

export default function AuthLayout({ children }: { children: ReactNode }) {
  const page = usePage()
  const { app } = page.props
  const t = useT()

  return (
    <Box mih="100vh" bg={PAGE_BACKGROUND}>
      <Box component="header" bg={NAVY} h={56} px="md">
        <Group h="100%" gap="sm" wrap="nowrap">
          <BrandMark />
          <Text fw={700} size="lg" c="white">
            {app.name}
          </Text>
          {app.environment !== "production" && (
            <EnvironmentBadge environment={app.environment} t={t} />
          )}
        </Group>
      </Box>
      <Container component="main" size={500} py={48}>
        <Stack gap="md">
          <BrandLogo name={app.name} />
          <FlashAlerts flash={page.flash ?? {}} />
          <Card withBorder radius="md" padding="xl" shadow="sm">
            {children}
          </Card>
          <Group justify="center">
            <SoftwareInfo name={app.name} software={app.software} t={t} />
          </Group>
        </Stack>
      </Container>
    </Box>
  )
}
