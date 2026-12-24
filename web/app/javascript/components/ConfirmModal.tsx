// 確かめの窓（画面で同じ形の Modal）: 中央に出し、中身の下に右寄せで「キャンセル」（閉じる）と実行のボタンを並べる。
// 中身・実行のボタンの文と色・送信中・押せないとき・キャンセルの文（既定は common.cancel）は画面ごとに渡す
import { Button, type ButtonProps, Group, Modal, type ModalProps, Stack, type StackProps } from "@mantine/core"
import type { ReactNode } from "react"
import { useT } from "@/lib/i18n"

type Props = {
  opened: boolean
  onClose: () => void
  title: ReactNode
  children: ReactNode
  okLabel: ReactNode
  onOk: () => void
  okColor?: ButtonProps["color"]
  loading?: boolean
  disabled?: boolean
  okTestId?: string
  cancelLabel?: ReactNode
  centered?: boolean
  size?: ModalProps["size"]
  stackProps?: StackProps & { "data-testid"?: string }
}

export default function ConfirmModal({
  opened,
  onClose,
  title,
  children,
  okLabel,
  onOk,
  okColor,
  loading,
  disabled,
  okTestId,
  cancelLabel,
  centered = true,
  size,
  stackProps,
}: Props) {
  const t = useT()
  return (
    <Modal opened={opened} onClose={onClose} title={title} centered={centered} size={size}>
      <Stack {...stackProps}>
        {children}
        <Group justify="flex-end">
          <Button variant="default" onClick={onClose}>
            {cancelLabel ?? t("common.cancel")}
          </Button>
          <Button color={okColor} loading={loading} disabled={disabled} onClick={onOk} data-testid={okTestId}>
            {okLabel}
          </Button>
        </Group>
      </Stack>
    </Modal>
  )
}
