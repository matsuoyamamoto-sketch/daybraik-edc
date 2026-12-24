// 新しいパスワードと確認の欄（パスワードの規則をサーバの文で出す。DS-02 2 章）
import { Text } from "@mantine/core"
import PasswordField from "@/components/PasswordField"
import { useT } from "@/lib/i18n"
import type { PasswordRules } from "@/types/auth"

type Props = {
  rules: PasswordRules
  password: string
  confirmation: string
  onPassword: (value: string) => void
  onConfirmation: (value: string) => void
}

export default function NewPasswordFields({ rules, password, confirmation, onPassword, onConfirmation }: Props) {
  const t = useT()
  return (
    <>
      <Text size="sm" c="dimmed">
        {rules.rules}
      </Text>
      <PasswordField
        label={t("identity.password.new")}
        name="password"
        autoComplete="new-password"
        required
        minLength={rules.min}
        maxLength={rules.max}
        value={password}
        onChange={(e) => onPassword(e.currentTarget.value)}
      />
      <PasswordField
        label={t("identity.password.confirmation")}
        name="password_confirmation"
        autoComplete="new-password"
        required
        maxLength={rules.max}
        value={confirmation}
        onChange={(e) => onConfirmation(e.currentTarget.value)}
      />
    </>
  )
}
