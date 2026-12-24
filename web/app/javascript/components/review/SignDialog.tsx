// 責任医師の署名のダイアログ（DS-10 4.2、DS-02 8 章。ユーザーの決定 2026-12-09）。署名者の氏名・署名の意味・対象を示し、
// 署名の再認証（そのセッションで最初の署名はログイン ID とパスワード、2 回目からはパスワードだけ）を送る。
// 対象が 2 件以上ならまとめての署名（1 回の再認証。DS-10 決定 11）。成功したら画面を読み直す。
// 公開の承認（DS-11 7.1）も同じダイアログで、targetType を渡さず extra（コメント）・title・submitLabel を渡す
import { router } from "@inertiajs/react"
import { Alert, Blockquote, Button, Group, List, Modal, ScrollArea, Stack, Text, TextInput } from "@mantine/core"
import { notifications } from "@mantine/notifications"
import { IconAlertTriangle, IconSignature } from "@tabler/icons-react"
import { useEffect, useState, type ReactNode } from "react"
import PasswordField from "@/components/PasswordField"
import { postJson } from "@/lib/http"
import { useT } from "@/lib/i18n"
import type { SignResponse } from "@/types/review"

type Props = {
  opened: boolean
  onClose: () => void
  url: string
  // 症例・フォームの署名（DS-10）。公開の承認では渡さない
  targetType?: "subject" | "form_instance"
  targets: { id: number; label: string }[]
  meaning: string
  signerName: string
  firstReauth: boolean
  // 署名の前に確かめること（未解決のクエリ・記録のないフォームなど。署名は止めない）
  notes?: ReactNode
  // 署名できたとき（応答の文言。画面に出す）
  onSigned?: (message: string) => void
  // 送る値に足すもの（公開の承認のコメントなど）と、題・送るボタンの文言（省けば署名の文言）
  extra?: Record<string, string>
  title?: string
  submitLabel?: string
}

export default function SignDialog({ opened, onClose, url, targetType, targets, meaning, signerName, firstReauth, notes, onSigned, extra, title, submitLabel }: Props) {
  const t = useT()
  const [login, setLogin] = useState("")
  const [password, setPassword] = useState("")
  const [first, setFirst] = useState(firstReauth)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [locked, setLocked] = useState(false)
  // 署名の後に画面を読み直すと、2 回目からはパスワードだけになる
  useEffect(() => setFirst(firstReauth), [firstReauth])

  const close = () => {
    setLogin("")
    setPassword("")
    setError(null)
    onClose()
    // ロックされたらセッションが終わる（読み直すとログインの画面へ）
    if (locked) router.reload()
  }

  const submit = async () => {
    setBusy(true)
    setError(null)
    try {
      const res = await postJson<SignResponse>(url, {
        ...(targetType ? { target_type: targetType, target_ids: targets.map((x) => x.id) } : {}),
        ...extra,
        login: first ? login : undefined,
        password,
      })
      setPassword("")
      if (res.ok) {
        setLogin("")
        onClose()
        notifications.show({ color: "teal", message: res.message })
        onSigned?.(res.message)
        router.reload()
      } else {
        setError(res.message)
        setLocked(res.locked)
        setFirst(res.first_reauth)
      }
    } catch {
      setPassword("")
      setError(t("signatures.dialog.failed"))
    } finally {
      setBusy(false)
    }
  }

  const many = targets.length > 1
  return (
    <Modal opened={opened} onClose={close} title={title ?? (many ? t("signatures.dialog.title_batch", { n: targets.length }) : t("signatures.dialog.title"))} centered size="lg" closeOnClickOutside={false}>
      <Stack data-testid="sign-dialog">
        <Text size="sm">{t("signatures.dialog.signer", { name: signerName })}</Text>
        <Blockquote color="indigo" p="sm" icon={<IconSignature size={18} />} iconSize={30} data-testid="sign-meaning">
          {meaning}
        </Blockquote>
        <div>
          <Text size="sm" fw={600}>
            {t("signatures.dialog.targets", { n: targets.length })}
          </Text>
          <ScrollArea.Autosize mah={160}>
            <List size="sm" className="edc-num" data-testid="sign-targets">
              {targets.map((x) => (
                <List.Item key={x.id}>{x.label}</List.Item>
              ))}
            </List>
          </ScrollArea.Autosize>
        </div>
        {notes}
        {error && (
          <Alert color="red" variant="light" icon={<IconAlertTriangle size={18} />} data-testid="sign-error">
            {locked ? t("signatures.dialog.locked") : error}
          </Alert>
        )}
        <Text size="sm">{first ? t("signatures.dialog.reauth_first") : t("signatures.dialog.reauth")}</Text>
        {first && (
          <TextInput
            label={t("signatures.dialog.login")}
            value={login}
            onChange={(e) => setLogin(e.currentTarget.value)}
            autoComplete="username"
            data-testid="sign-login"
          />
        )}
        <PasswordField
          label={t("signatures.dialog.password")}
          value={password}
          onChange={(e) => setPassword(e.currentTarget.value)}
          autoComplete="current-password"
          data-testid="sign-password"
        />
        <Group justify="flex-end">
          <Button variant="default" onClick={close}>
            {t("common.cancel")}
          </Button>
          <Button
            color="indigo"
            leftSection={<IconSignature size={16} />}
            loading={busy}
            disabled={locked || targets.length === 0 || password.length === 0 || (first && login.trim().length === 0)}
            onClick={submit}
            data-testid="sign-submit"
          >
            {submitLabel ?? (many ? t("signatures.dialog.submit_batch", { n: targets.length }) : t("signatures.dialog.submit"))}
          </Button>
        </Group>
      </Stack>
    </Modal>
  )
}
