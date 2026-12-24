// ログイン前の画面のお知らせ（使えないリンク・OAuth の誤りなど）。文はサーバが言語ファイルから作る
import { Link } from "@inertiajs/react"
import { Alert, Anchor, Code, Stack, Text } from "@mantine/core"
import { IconAlertTriangle } from "@tabler/icons-react"
import AuthLayout from "@/layout/AuthLayout"
import type { LinkData } from "@/types/auth"
import PageTitle from "@/components/PageTitle"

type Props = { title: string; message: string; code?: string | null; note?: string | null; link?: LinkData | null }

export default function AuthMessage({ title, message, code, note, link }: Props) {
  return (
    <Stack gap="md">
      <PageTitle size="h3">
        {title}
      </PageTitle>
      <Alert color="red" variant="light" icon={<IconAlertTriangle size={18} />} role="alert">
        {message}
      </Alert>
      {code && <Code data-testid="error-code">{code}</Code>}
      {note && <Text>{note}</Text>}
      {link && (
        <Anchor component={Link} href={link.href} size="sm">
          {link.label}
        </Anchor>
      )}
    </Stack>
  )
}

AuthMessage.layout = AuthLayout
