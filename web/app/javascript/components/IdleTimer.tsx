// 無操作の時間切れの予告（DS-02 7 章: 30 分で終了、25 分で予告と「延長」。DS-05 10 章）。
// サーバに最後に届いた時刻（画面の表示・Inertia の遷移・JSON の要求）から数える。「延長」は last_seen_at を更新する
import { Button, Group, Modal, Text } from "@mantine/core"
import { router } from "@inertiajs/react"
import { IconClockHour4 } from "@tabler/icons-react"
import { useCallback, useEffect, useRef, useState } from "react"
import { postJson, SERVER_CONTACT_EVENT } from "@/lib/http"
import type { Translate } from "@/lib/i18n"
import type { SessionTimeout } from "@/types"

type Props = { timeout: SessionTimeout; t: Translate }

function formatRemaining(ms: number): string {
  const total = Math.max(0, Math.ceil(ms / 1000))
  return `${Math.floor(total / 60)}:${String(total % 60).padStart(2, "0")}`
}

export default function IdleTimer({ timeout, t }: Props) {
  const lastContact = useRef(Date.now())
  const [remaining, setRemaining] = useState<number | null>(null)
  const [extending, setExtending] = useState(false)
  const [failed, setFailed] = useState(false)

  const touch = useCallback(() => {
    lastContact.current = Date.now()
    setRemaining(null)
  }, [])

  useEffect(() => {
    window.addEventListener(SERVER_CONTACT_EVENT, touch)
    const off = router.on("success", touch)
    const tick = window.setInterval(() => {
      const elapsed = Date.now() - lastContact.current
      if (elapsed >= timeout.idle_seconds * 1000) {
        window.clearInterval(tick)
        window.location.assign(`${timeout.login_path}?reason=idle_timeout`)
      } else if (elapsed >= timeout.warning_seconds * 1000) {
        setRemaining(timeout.idle_seconds * 1000 - elapsed)
      }
    }, 1000)
    return () => {
      window.removeEventListener(SERVER_CONTACT_EVENT, touch)
      off()
      window.clearInterval(tick)
    }
  }, [timeout, touch])

  const extend = async () => {
    setExtending(true)
    setFailed(false)
    try {
      await postJson(timeout.extend_path, {})
      touch()
    } catch {
      setFailed(true)
    } finally {
      setExtending(false)
    }
  }

  return (
    <Modal
      opened={remaining !== null}
      onClose={extend}
      withCloseButton={false}
      centered
      title={
        <Group gap="xs">
          <IconClockHour4 size={20} />
          <Text fw={700}>{t("session.idle_title")}</Text>
        </Group>
      }
    >
      <Text mb="md" data-testid="idle-remaining">
        {t("session.idle_body", { remaining: formatRemaining(remaining ?? 0) })}
      </Text>
      {failed && (
        <Text c="red" size="sm" mb="sm">
          {t("session.extend_failed")}
        </Text>
      )}
      <Group justify="flex-end">
        <Button color="navy" onClick={extend} loading={extending}>
          {t("session.extend")}
        </Button>
      </Group>
    </Modal>
  )
}
