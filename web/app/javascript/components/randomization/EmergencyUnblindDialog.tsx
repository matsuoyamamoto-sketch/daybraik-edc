// 緊急キーオープン（DS-09 8 章。ユーザーの決定 16: 症例の詳細のボタン→ダイアログ）。理由と署名の再認証（そのセッションで最初の署名は
// ログイン ID とパスワード、2 回目からはパスワードだけ。DS-02 8 章）を送り、応答の群をこのダイアログにだけ出す。
// 群はページの値・ブラウザの履歴に残さない（JSON の応答を React の状態に持ち、閉じたら消す）
import { router } from "@inertiajs/react"
import { Alert, Button, Group, Modal, Stack, Text, TextInput, Textarea, Title } from "@mantine/core"
import { IconAlertTriangle, IconKey } from "@tabler/icons-react"
import { useState } from "react"
import PasswordField from "@/components/PasswordField"
import { postJson } from "@/lib/http"
import { useT } from "@/lib/i18n"
import type { UnblindArm, UnblindResponse } from "@/types/data_capture"

type Props = {
  opened: boolean
  onClose: () => void
  url: string
  subjectNo: string
  allocationNo: string
  firstReauth: boolean
}

export default function EmergencyUnblindDialog({ opened, onClose, url, subjectNo, allocationNo, firstReauth }: Props) {
  const t = useT()
  const [reason, setReason] = useState("")
  const [login, setLogin] = useState("")
  const [password, setPassword] = useState("")
  const [first, setFirst] = useState(firstReauth)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [locked, setLocked] = useState(false)
  const [arms, setArms] = useState<UnblindArm[] | null>(null)

  const close = () => {
    const disclosed = arms !== null
    setArms(null)
    setReason("")
    setLogin("")
    setPassword("")
    setError(null)
    onClose()
    // 開示の記録を症例の詳細に出す（群は読み直しても出ない）。ロックされたらログインの画面へ
    if (disclosed || locked) router.reload()
  }

  const submit = async () => {
    setBusy(true)
    setError(null)
    try {
      const res = await postJson<UnblindResponse>(url, { reason, login: first ? login : undefined, password })
      setPassword("")
      if (res.ok) {
        setArms(res.arms)
      } else {
        setError(res.message)
        setLocked(res.locked)
        setFirst(res.first_reauth)
      }
    } catch {
      setPassword("")
      setError(t("randomization.unblind.failed"))
    } finally {
      setBusy(false)
    }
  }

  const reasonOk = reason.trim().length >= 5 && reason.trim().length <= 1000
  return (
    <Modal opened={opened} onClose={close} title={t("randomization.unblind.title")} centered size="lg" closeOnClickOutside={false}>
      <Stack data-testid="unblind-dialog">
        <Text fw={600} className="edc-num">
          {t("randomization.unblind.subject", { subject_no: subjectNo, allocation_no: allocationNo })}
        </Text>
        {arms ? (
          <>
            {/* 再割付の症例はすべての段の群（段の順。DS-09 決定 23） */}
            {arms.map((a) => (
              <Alert key={a.stage} color="red" variant="filled" icon={<IconKey size={20} />} data-testid="unblind-result">
                <Text size="sm">
                  {arms.length > 1 ? t("randomization.unblind.result_stage", { stage: a.stage, allocation_no: a.allocation_no }) : t("randomization.unblind.result")}
                </Text>
                <Title order={2} c="white">
                  {a.code} {a.name}
                </Title>
              </Alert>
            ))}
            <Text size="sm" c="dimmed">
              {t("randomization.unblind.result_note")}
            </Text>
            <Group justify="flex-end">
              <Button onClick={close} data-testid="unblind-close">
                {t("randomization.unblind.close")}
              </Button>
            </Group>
          </>
        ) : (
          <>
            <Alert color="orange" variant="light" icon={<IconAlertTriangle size={18} />}>
              {t("randomization.unblind.warning")}
            </Alert>
            {error && (
              <Alert color="red" variant="light" data-testid="unblind-error">
                {locked ? t("randomization.unblind.locked") : error}
              </Alert>
            )}
            <Textarea
              label={t("randomization.unblind.reason")}
              description={t("randomization.unblind.reason_hint")}
              value={reason}
              onChange={(e) => setReason(e.currentTarget.value)}
              autosize
              minRows={2}
              maxLength={1000}
              required
              data-testid="unblind-reason"
            />
            <Text size="sm">{first ? t("randomization.unblind.reauth_first") : t("randomization.unblind.reauth")}</Text>
            {first && (
              <TextInput
                label={t("randomization.unblind.login")}
                value={login}
                onChange={(e) => setLogin(e.currentTarget.value)}
                autoComplete="username"
                data-testid="unblind-login"
              />
            )}
            <PasswordField
              label={t("randomization.unblind.password")}
              value={password}
              onChange={(e) => setPassword(e.currentTarget.value)}
              autoComplete="current-password"
              data-testid="unblind-password"
            />
            <Group justify="flex-end">
              <Button variant="default" onClick={close}>
                {t("randomization.unblind.cancel")}
              </Button>
              <Button
                color="red"
                loading={busy}
                disabled={locked || !reasonOk || password.length === 0 || (first && login.trim().length === 0)}
                onClick={submit}
                data-testid="unblind-submit"
              >
                {t("randomization.unblind.submit")}
              </Button>
            </Group>
          </>
        )}
      </Stack>
    </Modal>
  )
}
