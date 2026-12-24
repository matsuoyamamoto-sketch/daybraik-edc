// テスト用の役（UAT・開発。DS-01 5.7。2026-12-16 のユーザーの決定）
// - TestRoleSwitcher: ヘッダーのボタン。試験の画面で、その試験の uat.test を持つ人に、UAT 用の施設と施設単位のロールを選ばせて切り替える
// - TestRoleBanner: 切り替えている間、メインの上に常に出す帯（いまの役と「テスト用の役をやめる」。段階 24-2 で細い帯 StatusStrip にした）
import { router } from "@inertiajs/react"
import { Button, Popover, Select, Stack, Text } from "@mantine/core"
import { IconFlask } from "@tabler/icons-react"
import { useState } from "react"
import StatusStrip from "@/components/StatusStrip"
import type { Translate } from "@/lib/i18n"
import type { TestRole } from "@/types"

export function TestRoleSwitcher({ testRole, t }: { testRole: TestRole; t: Translate }) {
  const sw = testRole.switch
  const active = testRole.active
  const [opened, setOpened] = useState(false)
  const [busy, setBusy] = useState(false)
  const pick = (options: { id: number }[], id: number | undefined) =>
    id !== undefined && options.some((o) => o.id === id) ? String(id) : null
  const [site, setSite] = useState<string | null>(sw ? pick(sw.sites, active?.site_id) : null)
  const [role, setRole] = useState<string | null>(sw ? pick(sw.roles, active?.role_id) : null)
  if (!sw) return null

  const send = () => {
    if (!site || !role) return
    setBusy(true)
    router.post(sw.url, { site_id: site, role_id: role }, { onFinish: () => setBusy(false), onSuccess: () => setOpened(false) })
  }

  return (
    <Popover opened={opened} onChange={setOpened} width={340} position="bottom-end" withArrow shadow="md">
      <Popover.Target>
        <Button
          size="xs"
          variant={active ? "filled" : "white"}
          color={active ? "grape" : "navy"}
          leftSection={<IconFlask size={14} />}
          onClick={() => setOpened((o) => !o)}
          data-testid="test-role-button"
        >
          {t("test_role.button")}
        </Button>
      </Popover.Target>
      <Popover.Dropdown>
        <Stack gap="sm">
          <Text fw={700} size="sm">
            {t("test_role.title")}
          </Text>
          <Text size="xs" c="dimmed">
            {t("test_role.help")}
          </Text>
          <Select
            label={t("test_role.site")}
            data={sw.sites.map((s) => ({ value: String(s.id), label: `${s.code}${t("common.paren", { text: s.name })}` }))}
            value={site}
            onChange={setSite}
            comboboxProps={{ withinPortal: false }}
            allowDeselect={false}
          />
          <Select
            label={t("test_role.role")}
            data={sw.roles.map((r) => ({ value: String(r.id), label: `${r.code}${t("common.paren", { text: r.name })}` }))}
            value={role}
            onChange={setRole}
            comboboxProps={{ withinPortal: false }}
            allowDeselect={false}
          />
          <Button size="xs" color="grape" onClick={send} loading={busy} disabled={!site || !role}>
            {t("test_role.switch")}
          </Button>
        </Stack>
      </Popover.Dropdown>
    </Popover>
  )
}

export function TestRoleBanner({ testRole, t }: { testRole: TestRole; t: Translate }) {
  const active = testRole.active
  const [busy, setBusy] = useState(false)
  if (!active) return null

  const end = () => {
    setBusy(true)
    router.delete(testRole.end_url, { onFinish: () => setBusy(false) })
  }
  return (
    <StatusStrip
      bg="grape.8"
      icon={<IconFlask size={16} />}
      testId="test-role-banner"
      action={
        <Button size="compact-xs" variant="white" color="grape" onClick={end} loading={busy} style={{ flexShrink: 0 }}>
          {t("test_role.end")}
        </Button>
      }
    >
      {t("test_role.banner", { site: active.site, site_name: active.site_name, role: active.role, role_name: active.role_name })}
    </StatusStrip>
  )
}
