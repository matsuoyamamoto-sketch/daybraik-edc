// ヘッダーの利用者のメニュー（段階 24-2。2026-12-21 のユーザーの選択「利用者のメニューにまとめる」）: 頭文字と氏名を押すと、
// ログイン ID・アカウント・MCP の接続（MCP を使える人だけ）・ログアウト。前はヘッダーに氏名（ログイン ID）とログアウトのボタン、
// サイドバーの「全体」にアカウントと MCP の接続を並べていた
import { Link } from "@inertiajs/react"
import { Avatar, Group, Menu, Text, UnstyledButton } from "@mantine/core"
import { IconChevronDown, IconLogout, IconPlugConnected, IconUser } from "@tabler/icons-react"
import { csrfToken } from "@/lib/http"
import type { Translate } from "@/lib/i18n"

type User = { name: string; login: string; menu: { account: string; connections: string | null } }

const LOGOUT_FORM = "edc-logout-form"

export default function UserMenu({ user, logoutPath, t }: { user: User; logoutPath: string; t: Translate }) {
  return (
    <>
      {/* ログアウトはフォームで送る（メニューは別の場所に描くため、メニューの項目がこのフォームを送る） */}
      <form
        id={LOGOUT_FORM}
        method="post"
        action={logoutPath}
        onSubmit={(e) => {
          // 送る直前のトークンを入れる（描いたときの値はログインの後に古くなりうる）
          const input = e.currentTarget.elements.namedItem("authenticity_token")
          if (input instanceof HTMLInputElement) input.value = csrfToken()
        }}
      >
        <input type="hidden" name="_method" value="delete" />
        <input type="hidden" name="authenticity_token" defaultValue={csrfToken()} />
      </form>
      <Menu position="bottom-end" width={240} shadow="md" withinPortal>
        <Menu.Target>
          <UnstyledButton aria-label={t("layout.user_menu")} data-testid="user-menu" c="white">
            <Group gap={8} wrap="nowrap">
              <Avatar name={user.name} color="initials" variant="filled" size={28} radius="xl" />
              <Text size="sm" c="white" visibleFrom="sm" maw={220} truncate>
                {user.name}
              </Text>
              <IconChevronDown size={14} />
            </Group>
          </UnstyledButton>
        </Menu.Target>
        <Menu.Dropdown>
          <Menu.Label>{t("layout.login_id", { login: user.login })}</Menu.Label>
          <Menu.Item component={Link} href={user.menu.account} leftSection={<IconUser size={16} />}>
            {t("nav.account")}
          </Menu.Item>
          {user.menu.connections && (
            <Menu.Item component={Link} href={user.menu.connections} leftSection={<IconPlugConnected size={16} />}>
              {t("nav.connections")}
            </Menu.Item>
          )}
          <Menu.Divider />
          <Menu.Item
            leftSection={<IconLogout size={16} />}
            onClick={() => (document.getElementById(LOGOUT_FORM) as HTMLFormElement | null)?.requestSubmit()}
          >
            {t("layout.logout")}
          </Menu.Item>
        </Menu.Dropdown>
      </Menu>
    </>
  )
}
