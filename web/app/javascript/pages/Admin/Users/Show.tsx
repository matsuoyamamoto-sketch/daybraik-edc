// 利用者の管理: 1 人の詳細と操作（ロック解除・無効化・再有効化・セッションの終了・再設定のリンク・多要素認証のリセット・
// 接続の失効）と、管理者権限の付け外し・招待の再送（2026-12-14）、利用者情報の変更（氏名・メール。2026-12-19）。
// 操作はすべて理由が必須で、監査証跡に残る（DS-02 3.1）
import { useForm } from "@inertiajs/react"
import { Button, Card, Divider, Fieldset, Group, List, Select, SimpleGrid, Stack, Text, TextInput, Title } from "@mantine/core"
import { IconSend } from "@tabler/icons-react"
import { type FormEvent, useState } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import InfoTable from "@/components/InfoTable"
import PageHeader from "@/components/PageHeader"
import PostButton from "@/components/PostButton"
import { RoleCheckboxes } from "@/components/InviteForm"
import ReasonForm from "@/components/ReasonForm"
import { useT } from "@/lib/i18n"

type Option = { value: string; label: string }
type Grant = { id: number; client: string; authorized_at: string; scopes: string }
type GlobalRole = { id: number; label: string; granted_at: string; revoke_url: string }
type Props = {
  user: {
    login: string
    name: string
    email: string | null
    status: string
    locked: string
    mfa: string
    recovery_remaining: number
    sessions: number
    last_login_at: string
    password_expires_at: string
    locale: string
    time_zone: string
  }
  global_roles: GlobalRole[]
  grantable_roles: Option[]
  grant_url: string
  resend_url: string | null
  assignments: string[]
  grants: Grant[]
  operations: { key: string; label: string; url: string }[]
  reset_mfa: { label: string; url: string }
  revoke_url: string
  verification_methods: Option[]
  profile: Profile
  previous_logins: { login: string; replaced_at: string }[]
}
type Profile = { name_ja: string; name_en: string; email: string; login: string; url: string | null }

// 利用者情報の変更（氏名・メールと理由）。メールアドレスを変えると（大文字・小文字だけの違いを除く）ログイン ID も変わるため、
// 確かめの窓を出す（DS-02 3.1。2026-12-19）
function ProfileForm({ profile, url }: { profile: Profile; url: string }) {
  const t = useT()
  const form = useForm({ name_ja: profile.name_ja, name_en: profile.name_en, email: profile.email, reason: "" })
  const [confirming, setConfirming] = useState(false)
  const moved = form.data.email.trim().toLowerCase() !== profile.email.toLowerCase()
  const send = () =>
    form.post(url, {
      preserveScroll: true,
      onSuccess: () => form.setData("reason", ""),
      onFinish: () => setConfirming(false),
    })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    if (moved) setConfirming(true)
    else send()
  }
  const field = (key: "name_ja" | "name_en" | "email", label: string, required: boolean) => (
    <TextInput
      label={label}
      required={required}
      maxLength={key === "email" ? 254 : 100}
      value={form.data[key]}
      onChange={(e) => form.setData(key, e.currentTarget.value)}
    />
  )
  return (
    <form onSubmit={submit} data-testid="profile-form">
      <Stack gap="sm">
        <SimpleGrid cols={{ base: 1, sm: 2 }}>
          {field("name_ja", t("members.name_ja"), true)}
          {field("name_en", t("members.name_en"), false)}
        </SimpleGrid>
        {field("email", t("account.email"), true)}
        <Group gap="xs" align="flex-end" wrap="nowrap">
          <TextInput
            aria-label={t("members.reason")}
            placeholder={t("members.reason")}
            required
            maxLength={200}
            value={form.data.reason}
            onChange={(e) => form.setData("reason", e.currentTarget.value)}
            style={{ flex: 1 }}
          />
          <Button type="submit" variant="light" loading={form.processing && !confirming}>
            {t("admin.users.profile.submit")}
          </Button>
        </Group>
      </Stack>
      <ConfirmModal
        opened={confirming}
        onClose={() => setConfirming(false)}
        title={t("admin.users.profile.confirm_title")}
        okLabel={t("admin.users.profile.confirm_ok")}
        onOk={send}
        okColor="red"
        loading={form.processing}
        okTestId="profile-confirm"
      >
        <Text size="sm">
          {t("admin.users.profile.confirm_body", { old: profile.login, new: form.data.email.trim().toLowerCase() })}
        </Text>
      </ConfirmModal>
    </form>
  )
}

function ResetMfaForm({ url, label, methods }: { url: string; label: string; methods: Option[] }) {
  const t = useT()
  const form = useForm({ verification_method: "", verification_note: "", reason: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(url, { preserveScroll: true, onSuccess: () => form.reset() })
  }
  return (
    <form onSubmit={submit}>
      <Fieldset legend={label}>
        <Stack gap="sm">
          <Text size="sm" c="dimmed">
            {t("admin.users.reset_mfa_hint")}
          </Text>
          <SimpleGrid cols={{ base: 1, sm: 2 }}>
            <Select
              aria-label={t("members.verification")}
              placeholder={t("members.verification")}
              data={methods}
              clearable
              value={form.data.verification_method || null}
              onChange={(v) => form.setData("verification_method", v ?? "")}
            />
            <TextInput
              aria-label={t("members.verification_note")}
              placeholder={t("members.verification_note")}
              maxLength={200}
              value={form.data.verification_note}
              onChange={(e) => form.setData("verification_note", e.currentTarget.value)}
            />
          </SimpleGrid>
          <TextInput
            aria-label={t("members.reason")}
            placeholder={t("members.reason")}
            required
            maxLength={200}
            value={form.data.reason}
            onChange={(e) => form.setData("reason", e.currentTarget.value)}
          />
          <div>
            <Button type="submit" variant="light" color="red" loading={form.processing}>
              {label}
            </Button>
          </div>
        </Stack>
      </Fieldset>
    </form>
  )
}

// 管理者権限を付ける（チェックボックスでいっぺんに複数と、理由。2026-12-14 のユーザーの決定）
function GrantForm({ url, roles }: { url: string; roles: Option[] }) {
  const t = useT()
  const form = useForm({ role_ids: [] as string[], reason: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(url, { preserveScroll: true, onSuccess: () => form.reset() })
  }
  return (
    <form onSubmit={submit} data-testid="global-role-grant">
      <Stack gap="xs">
        <RoleCheckboxes roles={roles} value={form.data.role_ids} onChange={(v) => form.setData("role_ids", v)} />
        <Group gap="xs" align="flex-end" wrap="nowrap">
          <TextInput
            aria-label={t("members.reason")}
            placeholder={t("members.reason")}
            required
            maxLength={200}
            value={form.data.reason}
            onChange={(e) => form.setData("reason", e.currentTarget.value)}
            size="xs"
            style={{ flex: 1 }}
          />
          <Button type="submit" size="xs" variant="light" loading={form.processing} disabled={form.data.role_ids.length === 0}>
            {t("admin.users.grant")}
          </Button>
        </Group>
      </Stack>
    </form>
  )
}

export default function AdminUsersShow(props: Props) {
  const { user, global_roles, grantable_roles, grant_url, resend_url, assignments, grants, operations, reset_mfa, revoke_url, profile } = props
  const t = useT()
  return (
    <Stack gap="lg">
      <PageHeader title={user.login} />
      <SimpleGrid cols={{ base: 1, lg: 2 }} spacing="lg">
        <Card withBorder padding="lg">
          <InfoTable
            rows={[
              { label: t("members.name"), value: user.name },
              { label: t("account.email"), value: user.email },
              { label: t("account.locale"), value: user.locale },
              { label: t("account.time_zone"), value: user.time_zone },
              { label: t("members.status"), value: user.status },
              { label: t("admin.users.locked"), value: user.locked },
              { label: t("admin.users.mfa"), value: user.mfa },
              { label: t("account.recovery_remaining"), value: user.recovery_remaining },
              { label: t("admin.users.sessions"), value: user.sessions },
              { label: t("admin.users.last_login"), value: user.last_login_at },
              { label: t("account.password_expires"), value: user.password_expires_at },
              ...(props.previous_logins.length > 0
                ? [
                    {
                      label: t("admin.users.previous_logins"),
                      value: (
                        <Stack gap={2} data-testid="previous-logins">
                          {props.previous_logins.map((h) => (
                            <Text key={h.login} size="sm">
                              {t("admin.users.previous_login", { login: h.login, time: h.replaced_at })}
                            </Text>
                          ))}
                        </Stack>
                      ),
                    },
                  ]
                : []),
            ]}
          />
          {resend_url && (
            <Group mt="md">
              <PostButton url={resend_url} leftSection={<IconSend size={14} />}>
                {t("admin.users.resend")}
              </PostButton>
            </Group>
          )}
        </Card>
        <Stack gap="lg">
          <Card withBorder padding="lg">
            <Title order={3} size="h4" mb="xs">
              {t("admin.users.global_roles")}
            </Title>
            <Text size="sm" c="dimmed" mb="sm">
              {t("admin.users.global_roles_hint")}
            </Text>
            <Stack gap="md" data-testid="global-roles">
              {global_roles.length === 0 && <Text c="dimmed">{t("admin.users.no_global_roles")}</Text>}
              {global_roles.map((r) => (
                <Stack key={r.id} gap={4} data-testid="global-role-held">
                  <Group gap="xs">
                    <Text size="sm" fw={500}>
                      {r.label}
                    </Text>
                    <Text size="xs" c="dimmed">
                      {t("admin.users.granted_at", { time: r.granted_at })}
                    </Text>
                  </Group>
                  <ReasonForm url={r.revoke_url} label={t("admin.users.revoke")} placeholder={t("members.reason")} maxLength={200} color="red" />
                </Stack>
              ))}
              {grantable_roles.length > 0 && (
                <>
                  <Divider />
                  <GrantForm url={grant_url} roles={grantable_roles} />
                </>
              )}
            </Stack>
          </Card>
          <Card withBorder padding="lg">
            <Title order={3} size="h4" mb="sm">
              {t("admin.users.assignments")}
            </Title>
            {assignments.length === 0 ? (
              <Text c="dimmed">{t("admin.users.no_assignments")}</Text>
            ) : (
              <List spacing={4} data-testid="assignments">
                {assignments.map((a) => (
                  <List.Item key={a}>{a}</List.Item>
                ))}
              </List>
            )}
          </Card>
          <Card withBorder padding="lg">
            <Title order={3} size="h4" mb="sm">
              {t("connections.title")}
            </Title>
            {grants.length === 0 ? (
              <Text c="dimmed">{t("connections.none")}</Text>
            ) : (
              <Stack gap="md">
                {grants.map((g) => (
                  <Stack key={g.id} gap={4}>
                    <Text size="sm">
                      {g.client} / {g.authorized_at} / {g.scopes}
                    </Text>
                    <ReasonForm
                      url={revoke_url}
                      label={t("connections.revoke")}
                      placeholder={t("members.reason")}
                      maxLength={200}
                      extra={{ family: String(g.id) }}
                      color="red"
                    />
                  </Stack>
                ))}
              </Stack>
            )}
          </Card>
        </Stack>
      </SimpleGrid>
      <Card withBorder padding="lg" maw={760}>
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("admin.users.profile.title")}
          </Title>
          <Text size="sm" c="dimmed">
            {profile.url ? t("admin.users.profile.hint") : t("admin.users.profile.self")}
          </Text>
          {profile.url && <ProfileForm profile={profile} url={profile.url} />}
        </Stack>
      </Card>
      <Card withBorder padding="lg" maw={760}>
        <Stack gap="md">
          <Title order={3} size="h4">
            {t("admin.users.operations")}
          </Title>
          <Text size="sm" c="dimmed">
            {t("admin.users.reason_required")}
          </Text>
          {operations.map((op) => (
            <ReasonForm key={op.key} url={op.url} label={op.label} placeholder={t("members.reason")} maxLength={200} />
          ))}
          <ResetMfaForm url={reset_mfa.url} label={reset_mfa.label} methods={props.verification_methods} />
        </Stack>
      </Card>
    </Stack>
  )
}
