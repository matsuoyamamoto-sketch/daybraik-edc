// アカウント（ログイン ID・氏名・メール・言語・タイムゾーン・パスワードの期限・復旧コードの残り）と、本人による氏名の変更（DS-02 3.1。
// 2026-12-19。メールアドレスとログイン ID は利用者の管理者だけが変える）と表示の設定（言語・タイムゾーン。段階 20 の 20-6。タイムゾーンは
// 検索できる一覧。保存すると次の画面からその言語・タイムゾーンになる）
import { Link, useForm } from "@inertiajs/react"
import { Alert, Anchor, Button, Card, Group, Select, SimpleGrid, Stack, Table, Text, TextInput, Title } from "@mantine/core"
import { IconAlertTriangle } from "@tabler/icons-react"
import type { FormEvent } from "react"
import { useT } from "@/lib/i18n"
import PageTitle from "@/components/PageTitle"

type Props = {
  account: {
    login: string
    email: string | null
    name_ja: string
    name_en: string
    password_expires_at: string
    recovery_remaining: number
    recovery_low: boolean
    locale: string
    time_zone: string
    locale_label: string
    time_zone_label: string
  }
  display: { locales: Option[]; time_zones: Option[] }
  urls: { password: string; recovery_codes: string; connections: string; name: string; display: string }
}

type Option = { value: string; label: string }

function NameForm({ account, url }: { account: Props["account"]; url: string }) {
  const t = useT()
  const form = useForm({ name_ja: account.name_ja, name_en: account.name_en })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(url, { preserveScroll: true })
  }
  const unchanged = form.data.name_ja.trim() === account.name_ja && form.data.name_en.trim() === account.name_en
  return (
    <form onSubmit={submit} data-testid="account-name-form">
      <Stack gap="sm">
        <Title order={3} size="h4">
          {t("account.name_edit")}
        </Title>
        <Text size="sm" c="dimmed">
          {t("account.name_hint")}
        </Text>
        <SimpleGrid cols={{ base: 1, sm: 2 }}>
          <TextInput
            label={t("account.name_ja")}
            required
            maxLength={100}
            value={form.data.name_ja}
            onChange={(e) => form.setData("name_ja", e.currentTarget.value)}
          />
          <TextInput
            label={t("account.name_en")}
            maxLength={100}
            value={form.data.name_en}
            onChange={(e) => form.setData("name_en", e.currentTarget.value)}
          />
        </SimpleGrid>
        <Group>
          <Button type="submit" variant="light" loading={form.processing} disabled={unchanged}>
            {t("account.name_save")}
          </Button>
        </Group>
      </Stack>
    </form>
  )
}

function DisplayForm({ account, options, url }: { account: Props["account"]; options: Props["display"]; url: string }) {
  const t = useT()
  const form = useForm({ locale: account.locale, time_zone: account.time_zone })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(url, { preserveScroll: true })
  }
  const unchanged = form.data.locale === account.locale && form.data.time_zone === account.time_zone
  return (
    <form onSubmit={submit} data-testid="account-display-form">
      <Stack gap="sm">
        <Title order={3} size="h4">
          {t("account.display_edit")}
        </Title>
        <Text size="sm" c="dimmed">
          {t("account.display_hint")}
        </Text>
        <SimpleGrid cols={{ base: 1, sm: 2 }}>
          <Select
            label={t("account.locale")}
            data={options.locales}
            value={form.data.locale}
            onChange={(v) => v && form.setData("locale", v)}
            allowDeselect={false}
            data-testid="account-locale"
          />
          <Select
            label={t("account.time_zone")}
            data={options.time_zones}
            value={form.data.time_zone}
            onChange={(v) => v && form.setData("time_zone", v)}
            searchable
            allowDeselect={false}
            nothingFoundMessage={t("account.errors.time_zone")}
            maxDropdownHeight={280}
            data-testid="account-time-zone"
          />
        </SimpleGrid>
        <Group>
          <Button type="submit" variant="light" loading={form.processing} disabled={unchanged}>
            {t("account.display_save")}
          </Button>
        </Group>
      </Stack>
    </form>
  )
}

export default function AccountsShow({ account, display, urls }: Props) {
  const t = useT()
  const name = [account.name_ja, account.name_en].filter(Boolean).join(" / ")
  const rows: [string, string | number | null][] = [
    [t("identity.login_id"), account.login],
    [t("account.name"), name],
    [t("account.email"), account.email],
    [t("account.locale"), account.locale_label],
    [t("account.time_zone"), account.time_zone_label],
    [t("account.password_expires"), account.password_expires_at],
    [t("account.recovery_remaining"), account.recovery_remaining],
  ]
  return (
    <Stack gap="md" maw={640}>
      <PageTitle>{t("account.title")}</PageTitle>
      {account.recovery_low && (
        <Alert color="orange" variant="light" icon={<IconAlertTriangle size={18} />} role="alert">
          {t("identity.mfa.codes_low", { remaining: account.recovery_remaining })}
        </Alert>
      )}
      <Card withBorder padding="lg">
        <Table variant="vertical" layout="fixed" withRowBorders>
          <Table.Tbody>
            {rows.map(([label, value]) => (
              <Table.Tr key={label}>
                <Table.Th w={200}>{label}</Table.Th>
                <Table.Td>{value}</Table.Td>
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      </Card>
      <Card withBorder padding="lg">
        <NameForm account={account} url={urls.name} />
      </Card>
      <Card withBorder padding="lg">
        <DisplayForm key={`${account.locale}:${account.time_zone}`} account={account} options={display} url={urls.display} />
      </Card>
      <Stack gap={4}>
        <Anchor component={Link} href={urls.password}>
          {t("identity.password.change_link")}
        </Anchor>
        <Anchor component={Link} href={urls.recovery_codes}>
          {t("identity.mfa.regenerate_link")}
        </Anchor>
        <Anchor component={Link} href={urls.connections}>
          {t("connections.title")}
        </Anchor>
      </Stack>
    </Stack>
  )
}
