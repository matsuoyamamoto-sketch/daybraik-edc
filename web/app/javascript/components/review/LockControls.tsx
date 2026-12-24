// フリーズ・ロックのメニューと表示（DS-10 6 章。ユーザーの決定 2026-12-09: 各画面のメニュー＋一覧）。フォーム・症例・試験の画面に置く。
// メニュー: かける（フリーズ・ロック）、フリーズの解除、ロックの解除の申請（承認はフリーズとロックの画面）。理由が必須。
// 表示: かかっているフリーズ・ロック（上の単位のものを含む）と、承認待ちの申請
import { Alert, Button, Menu, Stack, Text, Textarea } from "@mantine/core"
import { IconChevronDown, IconLock, IconLockOpen, IconSnowflake } from "@tabler/icons-react"
import { useState } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import { useSending } from "@/hooks/useSending"
import { useT } from "@/lib/i18n"
import type { LockInfo, LockLevel, LockMenuProps } from "@/types/review"

type Action = { kind: "apply"; level: LockLevel } | { kind: "release"; lock: LockInfo } | { kind: "request"; lock: LockInfo }

const back = () => window.location.pathname + window.location.search

export function LockMenuButton({ menu }: { menu: LockMenuProps }) {
  const t = useT()
  const [action, setAction] = useState<Action | null>(null)
  const [reason, setReason] = useState("")
  const { sending: busy, post } = useSending()
  const own = menu.locks.filter((l) => l.own)
  const releasable = own.filter((l) => l.can_release)
  const requestable = own.filter((l) => l.can_request)
  if (menu.can_apply.length === 0 && releasable.length === 0 && requestable.length === 0) return null

  const open = (a: Action) => {
    setReason("")
    setAction(a)
  }
  const submit = () => {
    if (!action) return
    const [url, data] =
      action.kind === "apply"
        ? [menu.urls.apply, { scope: menu.scope, target_id: menu.target_id, level: action.level, reason, back: back() }]
        : [action.kind === "release" ? menu.urls.release : menu.urls.request, { lock_id: action.lock.id, reason, back: back() }]
    post(url, data, {
      preserveScroll: true,
      onFinish: () => setAction(null),
    })
  }
  const title =
    action?.kind === "apply" ? t(`locks.menu.apply_${action.level}`) : action?.kind === "release" ? t("locks.menu.release") : t("locks.menu.request")

  return (
    <>
      <Menu position="bottom-end" withinPortal>
        <Menu.Target>
          <Button variant="default" leftSection={<IconLock size={16} />} rightSection={<IconChevronDown size={14} />} data-testid="lock-menu">
            {t("locks.menu.button")}
          </Button>
        </Menu.Target>
        <Menu.Dropdown>
          {menu.can_apply.includes("freeze") && (
            <Menu.Item leftSection={<IconSnowflake size={16} />} onClick={() => open({ kind: "apply", level: "freeze" })} data-testid="lock-apply-freeze">
              {t("locks.menu.apply_freeze")}
            </Menu.Item>
          )}
          {menu.can_apply.includes("lock") && (
            <Menu.Item leftSection={<IconLock size={16} />} onClick={() => open({ kind: "apply", level: "lock" })} data-testid="lock-apply-lock">
              {t("locks.menu.apply_lock")}
            </Menu.Item>
          )}
          {releasable.map((l) => (
            <Menu.Item key={l.id} leftSection={<IconLockOpen size={16} />} onClick={() => open({ kind: "release", lock: l })} data-testid="lock-release">
              {t("locks.menu.release")}
            </Menu.Item>
          ))}
          {requestable.map((l) => (
            <Menu.Item key={l.id} leftSection={<IconLockOpen size={16} />} onClick={() => open({ kind: "request", lock: l })} data-testid="lock-request">
              {t("locks.menu.request")}
            </Menu.Item>
          ))}
        </Menu.Dropdown>
      </Menu>
      <ConfirmModal
        opened={action !== null}
        onClose={() => setAction(null)}
        title={title}
        okLabel={title}
        okColor={action?.kind === "apply" && action.level === "lock" ? "dark" : "navy"}
        loading={busy}
        disabled={reason.trim().length < 2}
        onOk={submit}
        okTestId="lock-submit"
      >
        <Text size="sm">{t(`locks.menu.note_${action?.kind === "apply" ? action.level : (action?.kind ?? "release")}`, { scope: t(`locks.scopes.${menu.scope}`) })}</Text>
        {action?.kind === "request" && action.lock.scope === "study" && menu.key_open_done && (
          <Alert color="orange" variant="light" data-testid="lock-after-key-open">
            {t("randomization.key_open.after_lock_release")}
          </Alert>
        )}
        <Textarea
          label={t("locks.menu.reason")}
          value={reason}
          onChange={(e) => setReason(e.currentTarget.value)}
          autosize
          minRows={2}
          maxLength={1000}
          withAsterisk
          data-testid="lock-reason"
        />
      </ConfirmModal>
    </>
  )
}

// かかっているフリーズ・ロックの表示。subjectForms は症例の画面でフォームの単位のフリーズ・ロックの数を示す
export function LockBanner({ menu, error }: { menu: LockMenuProps; error?: string }) {
  const t = useT()
  const forms = menu.form_locks
  return (
    <>
      {error && (
        <Alert color="red" variant="light" data-testid="lock-error">
          {error}
        </Alert>
      )}
      {menu.level && (
        <Alert
          color={menu.level === "lock" ? "dark" : "blue"}
          variant="light"
          icon={menu.level === "lock" ? <IconLock size={18} /> : <IconSnowflake size={18} />}
          title={t(`locks.banner.${menu.scope}_${menu.level}`)}
          data-testid="lock-banner"
        >
          <Stack gap={4}>
            {menu.locks.map((l) => (
              <Text key={l.id} size="sm">
                {t("locks.banner.entry", {
                  scope: t(`locks.scopes.${l.scope}`),
                  level: t(`locks.levels.${l.level}`),
                  reason: l.reason,
                  by: l.by ?? "",
                  at: l.at ?? "",
                })}
                {l.request && (
                  <Text span size="sm" c="orange.8" ml="xs">
                    {t("locks.banner.pending", { by: l.request.by ?? "" })}
                  </Text>
                )}
              </Text>
            ))}
          </Stack>
        </Alert>
      )}
      {forms && forms.freeze + forms.lock > 0 && (
        <Text size="sm" c="dimmed" data-testid="lock-forms">
          {t("locks.banner.forms", { freeze: forms.freeze, lock: forms.lock })}
        </Text>
      )}
    </>
  )
}
