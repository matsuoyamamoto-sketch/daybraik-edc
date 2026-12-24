// サーバからのお知らせ（flash の alert・notice）。画面の枠（AppLayout・AuthLayout）が出す
import { Alert } from "@mantine/core"
import { IconAlertTriangle, IconCircleCheck } from "@tabler/icons-react"
import type { FlashData } from "@/types"

export default function FlashAlerts({ flash }: { flash: FlashData }) {
  return (
    <>
      {flash.alert && (
        <Alert color="red" variant="light" icon={<IconAlertTriangle size={18} />} role="alert">
          {flash.alert}
        </Alert>
      )}
      {flash.notice && (
        <Alert color="teal" variant="light" icon={<IconCircleCheck size={18} />} role="status">
          {flash.notice}
        </Alert>
      )}
    </>
  )
}
