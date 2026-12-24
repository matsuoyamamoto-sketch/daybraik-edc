// 画面編集の「変更を確かめる」の窓（DS-03 決定 10、11.1。2026-12-12 のユーザーの選択）: ためた直しをサーバで当てて検査した結果
// （読める差分・エラー・警告・未レビューの AI の要素・コメントが残らないこと）を見て、変更理由を書いて適用する。差分を一番上に出し、
// 警告は今回の直しで増えたものだけを開いて出す（前からある警告は閉じてまとめる。2026-12-12 のユーザーの選択）。
// 適用は新しい改訂を作り、その改訂の「変更点」へ移る（ブラウザの「編集中」はサーバの applied_from で消す）
import { Alert, Button, Group, Loader, Modal, Stack, Text, Textarea } from "@mantine/core"
import { useEffect, useState, type FormEvent } from "react"
import MessageList from "@/components/MessageList"
import SpecChanges from "@/components/spec/SpecChanges"
import WarningGroups from "@/components/WarningGroups"
import { useSending } from "@/hooks/useSending"
import { HttpError, postJson } from "@/lib/http"
import { useT } from "@/lib/i18n"
import type { EditPreview, SpecEditProps, SpecEdits } from "@/types/spec_view"

const REASON_MIN = 5

type Props = { opened: boolean; onClose: () => void; edit: SpecEditProps; edits: SpecEdits; tab: string }

async function failureMessage(error: unknown, fallback: string) {
  if (error instanceof HttpError) {
    try {
      const body = JSON.parse(error.message) as { message?: string }
      if (body.message) return body.message
    } catch {
      // JSON でない応答（500 など）は既定の文
    }
  }
  return fallback
}

function Body({ edit, edits, tab, onClose }: Omit<Props, "opened">) {
  const t = useT()
  const [preview, setPreview] = useState<EditPreview | null>(null)
  const [failure, setFailure] = useState<string | null>(null)
  const [reason, setReason] = useState("")
  const { sending, post } = useSending()
  useEffect(() => {
    const controller = new AbortController()
    postJson<EditPreview>(edit.urls.plan, { edits }, { signal: controller.signal })
      .then(setPreview)
      .catch(async (e: unknown) => {
        if (!controller.signal.aborted) setFailure(await failureMessage(e, t("study_build.edit.load_failed")))
      })
    return () => controller.abort()
  }, [])
  if (failure) {
    return (
      <Stack gap="md">
        <Alert color="red" variant="light" data-testid="edit-confirm-failure">
          {failure}
        </Alert>
        <Group>
          <Button variant="default" onClick={onClose}>
            {t("study_build.edit.cancel")}
          </Button>
        </Group>
      </Stack>
    )
  }
  if (!preview) {
    return (
      <Group gap="sm">
        <Loader size="sm" />
        <Text size="sm">{t("study_build.edit.loading")}</Text>
      </Group>
    )
  }
  const reasonOk = reason.trim().length >= REASON_MIN
  const submit = (e: FormEvent) => {
    e.preventDefault()
    post(
      edit.urls.apply,
      { edits: JSON.stringify(edits), change_reason: reason, digest: preview.digest, tab },
      { preserveState: false },
    )
  }
  return (
    <form onSubmit={submit}>
      <Stack gap="md" data-testid="edit-confirm">
        <Text fw={700}>{t("study_build.edit.modal_title", { from: preview.from, to: preview.to })}</Text>
        <SpecChanges title={t("study_build.edit.changes_title")} changes={preview.changes} hasBase />
        <MessageList tone="error" title={t("study_build.edit.errors_title")} messages={preview.errors} />
        {preview.no_change && (
          <Alert color="gray" variant="light">
            {t("study_build.edit.no_change")}
          </Alert>
        )}
        {preview.unreviewed > 0 && (
          <Alert color="orange" variant="light" data-testid="edit-confirm-unreviewed">
            {t("study_build.edit.unreviewed", { count: preview.unreviewed })}
          </Alert>
        )}
        <WarningGroups warnings={preview.warnings} />
        <Text size="xs" c="dimmed">
          {t("study_build.edit.comments_lost")}
        </Text>
        <Textarea
          label={t("study_build.edit.change_reason")}
          required
          minLength={REASON_MIN}
          maxLength={1000}
          autosize
          minRows={2}
          value={reason}
          onChange={(e) => setReason(e.currentTarget.value)}
          data-testid="edit-confirm-reason"
        />
        <Group>
          <Button type="submit" loading={sending} disabled={!preview.applicable || !reasonOk} data-testid="edit-confirm-apply">
            {t("study_build.edit.apply")}
          </Button>
          <Button variant="default" onClick={onClose} disabled={sending}>
            {t("study_build.edit.cancel")}
          </Button>
        </Group>
      </Stack>
    </form>
  )
}

export default function SpecEditConfirm({ opened, onClose, ...rest }: Props) {
  const t = useT()
  return (
    <Modal opened={opened} onClose={onClose} size="xl" title={t("study_build.edit.check")} styles={{ title: { fontWeight: 700 } }}>
      {opened && <Body {...rest} onClose={onClose} />}
    </Modal>
  )
}
