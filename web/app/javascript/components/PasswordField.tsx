// パスワードの欄。表示・非表示の切り替えのボタンの名前（読み上げ）を利用者の言語にする
import { PasswordInput, type PasswordInputProps } from "@mantine/core"
import { useT } from "@/lib/i18n"

export default function PasswordField(props: PasswordInputProps) {
  const t = useT()
  return <PasswordInput visibilityToggleButtonProps={{ "aria-label": t("common.toggle_password") }} {...props} />
}
