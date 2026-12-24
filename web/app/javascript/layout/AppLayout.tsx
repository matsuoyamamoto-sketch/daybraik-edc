// 画面の枠（UI のルール: AppShell。上部ヘッダー＋左サイドバー＋メイン）。
// ヘッダーはネイビー、メインの背景は #F8FAFC。ログイン前の画面は AuthLayout（中央のカード）。
// 非盲検の画面（props の unblinded。DS-09 12 章、ユーザーの決定 18）はヘッダーを濃いオレンジにし、メインの上に「非盲検」の帯を常に出す
// テスト用の役（UAT・開発。DS-01 5.7）: ヘッダーに切り替えのボタン（試験の uat.test を持つ人）、切り替えている間はメインの上に帯を常に出す
// 終了した試験（DS-13 4.3）: 試験の画面のメインの上に「終了しています」の帯（2026-12-18 のユーザーの選択。ボタンは隠さない）
// 段階 24-2（2026-12-21 のユーザーの選択）: サイドバーは 5 つの見出しとアイコン、一番上に試験の欄、パソコンの幅ではアイコンの列にたためる
// （ブラウザごとに覚える）。ヘッダーの右は利用者のメニュー。帯は 1 行の細い全幅の帯（StatusStrip）。環境の印は枠のバッジ
// 段階 24-4: たたんだときも一番上に試験の印（状態の色。マウスを重ねると試験 ID・試験名・状態）。たたんでいるかを中の画面に渡す
// （NavRailContext。クエリの窓を横に並べる幅）
import { ActionIcon, Alert, AppShell, Anchor, Badge, Box, Burger, Divider, Group, NavLink, ScrollArea, Stack, Text, ThemeIcon, Tooltip } from "@mantine/core"
import { useDisclosure, useLocalStorage, useMediaQuery } from "@mantine/hooks"
import { Link, usePage } from "@inertiajs/react"
import { IconAlertTriangle, IconArchive, IconFlask, IconKey, IconLayoutSidebarLeftCollapse, IconLayoutSidebarLeftExpand } from "@tabler/icons-react"
import type { ReactNode } from "react"
import { BrandMark } from "@/components/Brand"
import ClaudeCodeLauncher from "@/components/ClaudeCodeLauncher"
import EnvironmentBadge from "@/components/EnvironmentBadge"
import FlashAlerts from "@/components/FlashAlerts"
import IdleTimer from "@/components/IdleTimer"
import SoftwareInfo from "@/components/SoftwareInfo"
import StatusStrip from "@/components/StatusStrip"
import { TestRoleBanner, TestRoleSwitcher } from "@/components/TestRoleSwitcher"
import UserMenu from "@/components/UserMenu"
import { useT } from "@/lib/i18n"
import { STUDY_STATUS_COLORS } from "@/lib/studyStatus"
import { NavIcon } from "@/layout/navIcons"
import { HEADER_HEIGHT, NavRailContext } from "@/layout/shell"
import { NAVY, PAGE_BACKGROUND, UNBLINDED } from "@/theme"
import type { NavLink as NavLinkData, NavStudy } from "@/types"

// サイドバーの幅（広げたとき・アイコンの列にたたんだとき）
const NAV_WIDE = 248
const NAV_RAIL = 64

function SideLink({ link, active, rail }: { link: NavLinkData; active: boolean; rail: boolean }) {
  const unblinded = link.key === "rand_unblinded" // 非盲検はオレンジと鍵（前から）
  const item = (
    <NavLink
      component={Link}
      href={link.href}
      label={rail ? undefined : link.label}
      aria-label={rail ? link.label : undefined}
      active={active}
      variant="light"
      color={unblinded ? "orange" : undefined}
      leftSection={
        <Box c={unblinded ? "orange.7" : undefined} style={{ display: "flex" }}>
          <NavIcon name={link.key} />
        </Box>
      }
      // 見出しの分だけ縦に詰める（前は 1 項目 40px ほど。19 項目と見出しが 900px の高さに収まるように）
      py={5}
      styles={rail ? { root: { justifyContent: "center" }, section: { marginInlineEnd: 0 } } : undefined}
    />
  )
  return rail ? (
    <Tooltip label={link.label} position="right" withArrow>
      {item}
    </Tooltip>
  ) : (
    item
  )
}

// サイドバーの一番上の試験の欄（試験 ID・状態・試験名）
function StudyContext({ study }: { study: NavStudy }) {
  return (
    <Box px="sm" pb="xs" data-testid="nav-study">
      <Group gap={6} wrap="nowrap">
        <Text size="sm" fw={700} c="navy.6">
          {study.oid}
        </Text>
        <Badge size="xs" color={STUDY_STATUS_COLORS[study.status] ?? "gray"}>
          {study.status_label}
        </Badge>
      </Group>
      <Text size="xs" c="dimmed" lineClamp={2}>
        {study.name}
      </Text>
    </Box>
  )
}

// たたんだサイドバーの一番上の試験の印（段階 24-4）: 状態の色のアイコン。マウスを重ねるか Tab で選ぶと試験 ID・試験名・状態を出す
function StudyMark({ study }: { study: NavStudy }) {
  const t = useT()
  const label = `${study.oid} ${study.name}${t("common.paren", { text: study.status_label })}`
  return (
    <Group justify="center" pb={6}>
      <Tooltip label={label} position="right" withArrow multiline maw={280} events={{ hover: true, focus: true, touch: false }}>
        <ThemeIcon
          variant="light"
          color={STUDY_STATUS_COLORS[study.status] ?? "gray"}
          size={32}
          radius="md"
          role="img"
          aria-label={label}
          tabIndex={0}
          data-testid="nav-study-mark"
        >
          <IconFlask size={18} stroke={1.6} />
        </ThemeIcon>
      </Tooltip>
    </Group>
  )
}

export default function AppLayout({ children }: { children: ReactNode }) {
  const page = usePage()
  const { app, current_user, mcp_server, nav, nav_active, nav_study, session_timeout, password_expires_at, logout_path, unblinded, test_role, study_closed } =
    page.props
  const flash = page.flash ?? {}
  const t = useT()
  const [opened, { toggle }] = useDisclosure()
  // アイコンの列にたたむか（パソコンの幅だけ。ブラウザごとに覚える）。スマートフォンの幅はハンバーガーで開く今の形
  const [collapsed, setCollapsed] = useLocalStorage<boolean>({ key: "edc-nav-collapsed", defaultValue: false, getInitialValueInEffect: false })
  const desktop = useMediaQuery("(min-width: 48em)", true, { getInitialValueInEffect: false })
  const rail = Boolean(collapsed && desktop)
  const strips = Boolean(unblinded || test_role?.active || study_closed)

  return (
    <AppShell
      header={{ height: HEADER_HEIGHT }}
      navbar={{ width: rail ? NAV_RAIL : NAV_WIDE, breakpoint: "sm", collapsed: { mobile: !opened } }}
      padding="lg"
    >
      <AppShell.Header bg={unblinded ? UNBLINDED : NAVY} c="white" px="md">
        <Group h="100%" justify="space-between" wrap="nowrap">
          <Group gap="sm" wrap="nowrap">
            <Burger opened={opened} onClick={toggle} hiddenFrom="sm" size="sm" color="white" />
            <BrandMark />
            <Text fw={700} size="lg" c="white">
              {app.name}
            </Text>
            {app.environment !== "production" && <EnvironmentBadge environment={app.environment} t={t} onOrange={Boolean(unblinded)} />}
          </Group>
          {current_user && (
            <Group gap="md" wrap="nowrap">
              {test_role && <TestRoleSwitcher key={test_role.switch?.url ?? "none"} testRole={test_role} t={t} />}
              <UserMenu user={current_user} logoutPath={logout_path} t={t} />
            </Group>
          )}
        </Group>
      </AppShell.Header>

      <AppShell.Navbar p={rail ? "xs" : "sm"}>
        <AppShell.Section grow component={ScrollArea}>
          {nav_study && (rail ? <StudyMark study={nav_study} /> : <StudyContext study={nav_study} />)}
          <Stack gap={rail ? 4 : 8}>
            {nav.map((section, i) => (
              <div key={section.key}>
                {rail ? (
                  i > 0 && <Divider my={4} />
                ) : (
                  <Text size="xs" fw={700} c="dimmed" tt="uppercase" px="sm" mb={2}>
                    {section.label}
                  </Text>
                )}
                {section.links.map((link) => (
                  <SideLink key={link.key} link={link} active={link.key === nav_active} rail={rail} />
                ))}
              </div>
            ))}
          </Stack>
        </AppShell.Section>
        <AppShell.Section pt="xs" style={{ borderTop: "1px solid var(--edc-border)" }}>
          <Stack gap={4} align={rail ? "center" : "stretch"}>
            {current_user?.ai_tools && (
              // EDC の外の Claude Code を開く（ユーザーの決定 2026-12-12。サイドバーの一番下に固定。押すたびに作業フォルダを確かめる。
              // AI の下書きを作れる人（spec.define か query.draft。試験の画面ではその試験で）にだけ出す。DS-08 決定 12）
              <ClaudeCodeLauncher t={t} mcpServer={mcp_server} compact={rail} />
            )}
            {rail && <SoftwareInfo name={app.name} software={app.software} t={t} compact />}
            {/* ソフトの版とソースの入手先（OI-D16）と、たたむ・広げる（パソコンの幅だけ）の小さなボタンを一番下に */}
            <Group justify={rail ? "center" : "space-between"} wrap="nowrap" gap="xs">
              {!rail && (
                <Box px="sm">
                  <SoftwareInfo name={app.name} software={app.software} t={t} />
                </Box>
              )}
              <Tooltip label={rail ? t("nav.expand") : t("nav.collapse")} position="right" withArrow>
                <ActionIcon
                  visibleFrom="sm"
                  variant="subtle"
                  color="gray"
                  onClick={() => setCollapsed(!rail)}
                  aria-label={rail ? t("nav.expand") : t("nav.collapse")}
                  data-testid="nav-toggle"
                >
                  {rail ? <IconLayoutSidebarLeftExpand size={18} /> : <IconLayoutSidebarLeftCollapse size={18} />}
                </ActionIcon>
              </Tooltip>
            </Group>
          </Stack>
        </AppShell.Section>
      </AppShell.Navbar>

      <AppShell.Main bg={PAGE_BACKGROUND}>
        {strips && (
          // メインの上の細い帯: 余白の外まで全幅に（AppShell の padding="lg" を打ち消す）
          <Box mx="calc(var(--mantine-spacing-lg) * -1)" mt="calc(var(--mantine-spacing-lg) * -1)" mb="md">
            {unblinded && (
              <StatusStrip bg={UNBLINDED} icon={<IconKey size={16} />} testId="unblinded-banner">
                {t("randomization.unblinded.banner")}
              </StatusStrip>
            )}
            {test_role && <TestRoleBanner testRole={test_role} t={t} />}
            {study_closed && (
              <StatusStrip
                bg="gray.7"
                icon={<IconArchive size={16} />}
                testId="study-closed-banner"
                action={
                  study_closed.url &&
                  nav_active !== "lifecycle" && (
                    <Anchor component={Link} href={study_closed.url} size="sm" c="white" underline="always" style={{ flexShrink: 0 }}>
                      {t("lifecycle.banner.link")}
                    </Anchor>
                  )
                }
              >
                {t(`lifecycle.banner.${study_closed.status}`, { at: study_closed.at ?? "" })}
              </StatusStrip>
            )}
          </Box>
        )}
        <Stack gap="sm" mb={flash.alert || flash.notice || password_expires_at ? "md" : 0}>
          {password_expires_at && (
            <Alert color="orange" variant="light" icon={<IconAlertTriangle size={18} />}>
              {t("layout.password_expiring", { date: new Date(password_expires_at).toLocaleString() })}
            </Alert>
          )}
          <FlashAlerts flash={flash} />
        </Stack>
        <NavRailContext.Provider value={rail}>{children}</NavRailContext.Provider>
      </AppShell.Main>
      {current_user && <IdleTimer timeout={session_timeout} t={t} />}
    </AppShell>
  )
}
