// Claude Code などの接続の同意（OAuth 2.1 の認可。DS-02 11.2）。承認・拒否は通常のフォームで送る
// （応答は外部のリダイレクト先（Claude Code の受け口）への移動のため、Inertia の要求にしない）
import { Alert, Badge, Button, Code, Group, List, Stack, Text, Title } from "@mantine/core"
import AuthLayout from "@/layout/AuthLayout"
import { csrfToken } from "@/lib/http"
import { useT } from "@/lib/i18n"
import PageTitle from "@/components/PageTitle"

type FormData = { action: string; method: "post" | "delete"; fields: Record<string, string> }
type Props = {
  env_label: string
  client: string
  scopes: { scope: string; label: string }[]
  not_granted: string[]
  approve: FormData
  deny: FormData
}

function HiddenForm({ form, label, variant }: { form: FormData; label: string; variant: "filled" | "default" }) {
  return (
    <form method="post" action={form.action}>
      <input type="hidden" name="authenticity_token" value={csrfToken()} />
      {form.method === "delete" && <input type="hidden" name="_method" value="delete" />}
      {Object.entries(form.fields).map(([name, value]) => (
        <input key={name} type="hidden" name={name} value={value} />
      ))}
      <Button type="submit" variant={variant}>
        {label}
      </Button>
    </form>
  )
}

export default function OauthConsent({ env_label, client, scopes, not_granted, approve, deny }: Props) {
  const t = useT()
  return (
    <Stack gap="md">
      <PageTitle size="h3">
        {t("oauth.consent.title")}
      </PageTitle>
      <Group>
        <Badge color="navy" variant="light" size="lg" role="status">
          {t("oauth.consent.env", { env: env_label })}
        </Badge>
      </Group>
      <Text>{t("oauth.consent.lead", { client })}</Text>
      <Title order={3} size="h4">
        {t("oauth.consent.scopes")}
      </Title>
      <List spacing="xs" data-testid="oauth-scopes">
        {scopes.map((s) => (
          <List.Item key={s.scope}>
            {s.label} <Code>{s.scope}</Code>
          </List.Item>
        ))}
      </List>
      {not_granted.length > 0 && (
        <Alert color="orange" variant="light">
          {t("oauth.consent.not_granted", { scopes: not_granted.join(" ") })}
        </Alert>
      )}
      <Text size="sm" c="dimmed">
        {t("oauth.consent.note")}
      </Text>
      <Group>
        <HiddenForm form={approve} label={t("oauth.consent.approve")} variant="filled" />
        <HiddenForm form={deny} label={t("oauth.consent.deny")} variant="default" />
      </Group>
    </Stack>
  )
}

OauthConsent.layout = AuthLayout
