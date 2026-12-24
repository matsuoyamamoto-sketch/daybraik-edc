// 復旧コード（アカウントの画面から作り直した直後）
import { Card } from "@mantine/core"
import RecoveryCodesBody from "@/components/auth/RecoveryCodesBody"

export default function AccountsRecoveryCodes(props: { codes: string[]; continue_path: string }) {
  return (
    <Card withBorder padding="lg" maw={560}>
      <RecoveryCodesBody {...props} />
    </Card>
  )
}
