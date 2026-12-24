// SDV（DS-10 5 章。ユーザーの決定 2026-12-09: フォームの画面で項目ごとに印とチェック、下のバーで記録、取り消しは印から理由を付けて）。
// 印: SDV 済み（今の版に記録）・未了・SDV 後に修正（前の版にだけ記録。SDV した値を項目の下に示す）
import { router } from "@inertiajs/react"
import { Badge, Button, Checkbox, Group, Paper, Text, Textarea, Tooltip } from "@mantine/core"
import { IconChecks, IconEyeCheck } from "@tabler/icons-react"
import { useState } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import { useSending } from "@/hooks/useSending"
import { useT } from "@/lib/i18n"
import type { SdvMark, SdvProps } from "@/types/review"

const back = () => window.location.pathname + window.location.search

type MarkProps = { mark: SdvMark; canRecord: boolean; selected: boolean; onToggle: () => void; onRevoke: () => void; testId: string }

export function SdvMarkControl({ mark, canRecord, selected, onToggle, onRevoke, testId }: MarkProps) {
  const t = useT()
  if (mark.status === "done") {
    const label = t("sdv.mark.done_by", { by: mark.by ?? "", at: mark.at ?? "" })
    return (
      <Tooltip label={canRecord ? `${label} ${t("sdv.mark.revoke_hint")}` : label} withArrow>
        <Badge
          variant="light"
          color="teal"
          mb={8}
          leftSection={<IconEyeCheck size={12} />}
          style={canRecord ? { cursor: "pointer" } : undefined}
          onClick={canRecord ? onRevoke : undefined}
          data-testid={`${testId}-sdv`}
          data-sdv="done"
        >
          {t("sdv.mark.done")}
        </Badge>
      </Tooltip>
    )
  }
  return (
    <Group gap={4} mb={8} wrap="nowrap" data-testid={`${testId}-sdv`} data-sdv={mark.status}>
      <Badge variant="light" color={mark.status === "modified" ? "orange" : "gray"}>
        {t(`sdv.mark.${mark.status}`)}
      </Badge>
      {canRecord && <Checkbox size="xs" checked={selected} onChange={onToggle} aria-label={t("sdv.mark.select")} data-testid={`${testId}-sdv-check`} />}
    </Group>
  )
}

export function SdvModifiedNote({ mark }: { mark: SdvMark }) {
  const t = useT()
  if (mark.status !== "modified") return null
  return (
    <Text size="xs" c="orange.8" data-testid="sdv-modified-note">
      {t("sdv.mark.previous", { value: mark.previous ?? "", by: mark.by ?? "", at: mark.at ?? "" })}
    </Text>
  )
}

type BarProps = { sdv: SdvProps; selected: number[]; onClear: () => void; dirty: boolean }

export function SdvBar({ sdv, selected, onClear, dirty }: BarProps) {
  const t = useT()
  const { sending: busy, post: send } = useSending()
  const post = (scope: "items" | "form") => {
    send(
      sdv.urls.record,
      // 一覧から開いたときは return_to を付け、記録に成功したら一覧へ戻る（失敗したら誤りを見せるため back のフォームへ）
      { form_instance_id: sdv.form_instance_id, scope, item_data_ids: scope === "items" ? selected : undefined, back: back(),
        ...(sdv.return_to ? { return_to: sdv.return_to } : {}) },
      {
        preserveScroll: true,
        onSuccess: onClear,
      },
    )
  }
  return (
    <Paper withBorder p="sm" shadow="sm" data-testid="sdv-bar">
      <Group justify="space-between" gap="sm">
        <Group gap="sm">
          <IconEyeCheck size={18} />
          <Text size="sm" fw={600}>
            {t("sdv.bar.progress", { done: sdv.done, required: sdv.required })}
          </Text>
          {sdv.modified > 0 && (
            <Badge variant="light" color="orange">
              {t("sdv.bar.modified", { n: sdv.modified })}
            </Badge>
          )}
        </Group>
        {sdv.can_record && (
          <Group gap="sm">
            {dirty && (
              <Text size="xs" c="dimmed">
                {t("sdv.bar.dirty")}
              </Text>
            )}
            <Button variant="light" color="teal" leftSection={<IconEyeCheck size={16} />} disabled={selected.length === 0 || dirty} loading={busy} onClick={() => post("items")} data-testid="sdv-record-selected">
              {t("sdv.bar.selected", { n: selected.length })}
            </Button>
            <Button color="teal" leftSection={<IconChecks size={16} />} disabled={dirty} loading={busy} onClick={() => post("form")} data-testid="sdv-record-form">
              {t("sdv.bar.form")}
            </Button>
          </Group>
        )}
      </Group>
    </Paper>
  )
}

export function SdvRevokeModal({ sdv, mark, onClose }: { sdv: SdvProps; mark: SdvMark | null; onClose: () => void }) {
  const t = useT()
  const [reason, setReason] = useState("")
  const submit = () => {
    if (!mark?.record_id) return
    router.post(sdv.urls.revoke, { record_id: mark.record_id, reason, back: back() }, { preserveScroll: true, onFinish: () => (setReason(""), onClose()) })
  }
  return (
    <ConfirmModal
      opened={mark !== null}
      onClose={onClose}
      title={t("sdv.revoke.title")}
      okLabel={t("sdv.revoke.submit")}
      okColor="red"
      disabled={reason.trim().length < 2}
      onOk={submit}
      okTestId="sdv-revoke-submit"
    >
      <Text size="sm">{t("sdv.revoke.body", { by: mark?.by ?? "", at: mark?.at ?? "" })}</Text>
      <Textarea label={t("sdv.revoke.reason")} value={reason} onChange={(e) => setReason(e.currentTarget.value)} autosize minRows={2} maxLength={1000} withAsterisk data-testid="sdv-revoke-reason" />
    </ConfirmModal>
  )
}
