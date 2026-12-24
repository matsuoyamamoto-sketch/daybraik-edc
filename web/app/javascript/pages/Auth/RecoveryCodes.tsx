// 復旧コード（多要素認証の再登録・招待の有効化の直後。中央のカード）
import RecoveryCodesBody from "@/components/auth/RecoveryCodesBody"
import AuthLayout from "@/layout/AuthLayout"

export default function AuthRecoveryCodes(props: { codes: string[]; continue_path: string }) {
  return <RecoveryCodesBody {...props} />
}

AuthRecoveryCodes.layout = AuthLayout
