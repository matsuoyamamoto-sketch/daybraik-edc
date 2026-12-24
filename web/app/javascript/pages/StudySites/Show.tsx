// 試験の施設の詳細（DS-04 8 章）: 情報、状態の変更（条件が足りなければ足りないものを示す）、属性（施設名・医療機関コードを含む）の
// 変更（site.manage）。変更理由は登録再開・終了・中止・中止から戻すときだけ求める。中止の間は属性を変えず、準備中に戻すだけ（2026-12-16）。
// 準備中の施設は、担当者の付与が一度もなければ理由を入れて削除できる（確かめの窓。2026-12-18。DS-04 決定 11）
import { Link, useForm } from "@inertiajs/react"
import { Anchor, Badge, Button, Card, Checkbox, Group, List, Select, SimpleGrid, Stack, Text, TextInput, Title } from "@mantine/core"
import { modals } from "@mantine/modals"
import type { ChangeEvent, FormEvent } from "react"
import InfoTable from "@/components/InfoTable"
import PageHeader from "@/components/PageHeader"
import { useT } from "@/lib/i18n"
import { keepInputOnFailure } from "@/lib/visit"
import { CheckMark, SITE_CHECKS, SITE_STATUS_COLORS, type SiteChecks } from "./Index"

type Transition = { to: string; label: string; ready: boolean; reason_required: boolean; message: string }
// 削除の欄（準備中の施設だけ）。blocked は消せない理由（付与の記録がある）
type DeleteInfo = { url: string; lock_version: number; blocked: string | null }
type Manage = {
  lock_version: number
  site_code_editable: boolean
  editable: boolean
  values: { site_code: string; institution_code: string; name_ja: string; name_en: string; timezone: string } & SiteChecks
  transitions: Transition[]
  urls: { status: string; update: string }
  delete: DeleteInfo | null
}
type Props = {
  study: { id: number; oid: string }
  site: {
    site_code: string
    name: string
    institution_code: string
    status: string
    status_code: string
    status_changed: string
    timezone: string
    pi: string
    subjects: number
    open_queries: number
  } & SiteChecks
  manage: Manage | null
  closed: boolean
  cancelled: boolean
  urls: { list: string }
}

function StatusForm({ manage }: { manage: Manage }) {
  const t = useT()
  const ready = manage.transitions.filter((tr) => tr.ready)
  const form = useForm({ lock_version: manage.lock_version, to: ready[0]?.to ?? "", reason: "" })
  const reasonRequired = ready.find((tr) => tr.to === form.data.to)?.reason_required ?? false
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(manage.urls.status, { preserveScroll: true, preserveState: keepInputOnFailure })
  }
  return (
    <Stack gap="sm">
      <Title order={3} size="h4">
        {t("sites.status.title")}
      </Title>
      {manage.transitions.length === 0 ? (
        <Text c="dimmed">{t("sites.status.none")}</Text>
      ) : (
        <>
          <List size="sm" spacing={4} data-testid="transitions">
            {manage.transitions.map((tr) => (
              <List.Item key={tr.to}>
                <Text span fw={600}>
                  {tr.label}
                </Text>
                ：<Text span c={tr.ready ? "teal.8" : "orange.8"}>{tr.message}</Text>
              </List.Item>
            ))}
          </List>
          {ready.length > 0 && (
            <form onSubmit={submit}>
              <Stack gap="sm">
                <Select
                  label={t("sites.status.to")}
                  data={ready.map((tr) => ({ value: tr.to, label: tr.label }))}
                  allowDeselect={false}
                  value={form.data.to}
                  onChange={(v) => form.setData("to", v ?? "")}
                  maw={240}
                />
                {form.data.to === "closed" && (
                  <Text size="sm" c="orange.8">
                    {t("sites.status.close_hint")}
                  </Text>
                )}
                {form.data.to === "cancelled" && (
                  <Text size="sm" c="dimmed">
                    {t("sites.status.cancel_hint")}
                  </Text>
                )}
                {reasonRequired && (
                  <TextInput
                    label={t("sites.reason")}
                    required
                    minLength={5}
                    maxLength={1000}
                    value={form.data.reason}
                    onChange={(e) => form.setData("reason", e.currentTarget.value)}
                  />
                )}
                <div>
                  <Button type="submit" loading={form.processing}>
                    {t("sites.status.submit")}
                  </Button>
                </div>
              </Stack>
            </form>
          )}
        </>
      )}
    </Stack>
  )
}

function EditForm({ manage }: { manage: Manage }) {
  const t = useT()
  const form = useForm({ lock_version: manage.lock_version, ...manage.values })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.patch(manage.urls.update, { preserveScroll: true, preserveState: keepInputOnFailure })
  }
  const field = (name: "site_code" | "institution_code" | "name_ja" | "name_en" | "timezone") => ({
    value: form.data[name],
    onChange: (e: ChangeEvent<HTMLInputElement>) => form.setData(name, e.currentTarget.value),
  })
  return (
    <form onSubmit={submit}>
      <Stack gap="sm">
        <Title order={3} size="h4">
          {t("sites.edit.title")}
        </Title>
        <TextInput
          label={t("sites.fields.site_code")}
          description={manage.site_code_editable ? undefined : t("sites.edit.site_code_pending_only")}
          required
          maxLength={10}
          readOnly={!manage.site_code_editable}
          maw={240}
          {...field("site_code")}
        />
        <SimpleGrid cols={{ base: 1, sm: 2 }}>
          <TextInput label={t("sites.fields.name_ja")} required maxLength={200} {...field("name_ja")} />
          <TextInput label={t("sites.fields.name_en")} maxLength={200} {...field("name_en")} />
          <TextInput
            label={t("sites.fields.institution_code")}
            description={t("sites.edit.institution_hint")}
            maxLength={20}
            {...field("institution_code")}
          />
        </SimpleGrid>
        <Group gap="xl">
          {SITE_CHECKS.map((c) => (
            <Checkbox
              key={c}
              label={t(`sites.fields.${c}`)}
              checked={form.data[c]}
              onChange={(e) => form.setData(c, e.currentTarget.checked)}
            />
          ))}
        </Group>
        <TextInput label={t("sites.fields.timezone")} required maxLength={64} maw={360} {...field("timezone")} />
        <div>
          <Button type="submit" loading={form.processing}>
            {t("sites.edit.submit")}
          </Button>
        </div>
      </Stack>
    </form>
  )
}

function DeleteForm({ info, site }: { info: DeleteInfo; site: { site_code: string; name: string } }) {
  const t = useT()
  const form = useForm({ lock_version: info.lock_version, reason: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    modals.openConfirmModal({
      title: t("sites.delete.confirm_title", { site: site.site_code }),
      children: <Text size="sm">{t("sites.delete.confirm_body", { site: site.site_code, name: site.name })}</Text>,
      labels: { confirm: t("sites.delete.confirm_ok"), cancel: t("sites.delete.cancel") },
      confirmProps: { color: "red" },
      onConfirm: () => form.delete(info.url, { preserveScroll: true, preserveState: keepInputOnFailure }),
    })
  }
  return (
    <Stack gap="sm" data-testid="site-delete">
      <Title order={3} size="h4">
        {t("sites.delete.title")}
      </Title>
      {info.blocked ? (
        <Text size="sm" c="dimmed">
          {info.blocked}
        </Text>
      ) : (
        <form onSubmit={submit}>
          <Stack gap="sm">
            <Text size="sm" c="dimmed">
              {t("sites.delete.hint")}
            </Text>
            <TextInput
              label={t("sites.delete.reason")}
              required
              minLength={5}
              maxLength={1000}
              value={form.data.reason}
              onChange={(e) => form.setData("reason", e.currentTarget.value)}
            />
            <div>
              <Button type="submit" color="red" variant="light" loading={form.processing}>
                {t("sites.delete.submit")}
              </Button>
            </div>
          </Stack>
        </form>
      )}
    </Stack>
  )
}

export default function StudySitesShow({ study, site, manage, closed, cancelled, urls }: Props) {
  const t = useT()
  return (
    <Stack gap="lg">
      <PageHeader title={t("sites.show.title", { oid: study.oid, site: site.site_code })} />
      <Anchor component={Link} href={urls.list} size="sm">
        {t("sites.back_to_list")}
      </Anchor>
      <Card withBorder padding="lg" maw={960}>
        <InfoTable
          rows={[
            { label: t("sites.fields.site_code"), value: site.site_code },
            { label: t("sites.fields.name"), value: site.name },
            { label: t("sites.fields.institution_code"), value: site.institution_code },
            {
              label: t("sites.fields.status"),
              value: (
                <Stack gap={2}>
                  <Badge variant="light" color={SITE_STATUS_COLORS[site.status_code]}>
                    {site.status}
                  </Badge>
                  <Text size="xs" c="dimmed">
                    {site.status_changed}
                  </Text>
                </Stack>
              ),
            },
            ...SITE_CHECKS.map((c) => ({ label: t(`sites.fields.${c}`), value: <CheckMark done={site[c]} /> })),
            { label: t("sites.fields.timezone"), value: site.timezone },
            { label: t("sites.fields.principal_investigator"), value: site.pi },
            { label: t("sites.fields.subjects"), value: site.subjects },
            { label: t("sites.fields.open_queries"), value: site.open_queries },
          ]}
        />
      </Card>
      {manage && (
        <>
          <Card withBorder padding="lg" maw={960}>
            <StatusForm manage={manage} />
          </Card>
          {manage.editable && (
            <Card withBorder padding="lg" maw={960}>
              <EditForm manage={manage} />
            </Card>
          )}
          {manage.delete && (
            <Card withBorder padding="lg" maw={960}>
              <DeleteForm info={manage.delete} site={site} />
            </Card>
          )}
        </>
      )}
      {closed && (
        <Text size="sm" c="dimmed">
          {t("sites.show.closed")}
        </Text>
      )}
      {cancelled && (
        <Text size="sm" c="dimmed" data-testid="cancelled-note">
          {t("sites.show.cancelled")}
        </Text>
      )}
    </Stack>
  )
}
