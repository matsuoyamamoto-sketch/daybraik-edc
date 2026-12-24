// 1 回の押下で送る操作のボタン（再送・失効・取り下げなど）。confirm を渡すと確かめてから送る
import { router } from "@inertiajs/react"
import { Button, type ButtonProps, Text } from "@mantine/core"
import { modals } from "@mantine/modals"
import { useState, type ReactNode } from "react"

type Props = ButtonProps & {
  url: string
  data?: Record<string, string | number | null>
  confirm?: { title: string; body: string; ok: string; cancel: string }
  children: ReactNode
}

export default function PostButton({ url, data = {}, confirm, children, ...button }: Props) {
  const [busy, setBusy] = useState(false)
  const send = () => {
    setBusy(true)
    router.post(url, data, { preserveScroll: true, onFinish: () => setBusy(false) })
  }
  const click = () => {
    if (!confirm) return send()
    modals.openConfirmModal({
      title: confirm.title,
      children: <Text size="sm">{confirm.body}</Text>,
      labels: { confirm: confirm.ok, cancel: confirm.cancel },
      onConfirm: send,
    })
  }
  return (
    <Button size="xs" variant="light" loading={busy} onClick={click} {...button}>
      {children}
    </Button>
  )
}
