// 試験の画面（試験の情報・各画面への入口・ロール。DS-03 11 章）
// 段階 24-4（2026-12-21 のユーザーの選択）: 題の試験 ID を枠の印に分け、状態はホームと同じ色のバッジ、入口はサイドバーと同じアイコンの
// 付いた押せる行の並び
import { Head, Link, useForm } from "@inertiajs/react"
import { Anchor, Badge, Button, Card, Group, NavLink, NumberInput, SimpleGrid, Stack, Text, TextInput, Title } from "@mantine/core"
import { IconChevronRight } from "@tabler/icons-react"
import type { FormEvent } from "react"
import InfoTable from "@/components/InfoTable"
import PageHeader from "@/components/PageHeader"
import RoleMatrix, { type MatrixRole, type PermissionGroup } from "@/components/RoleMatrix"
import { LockBanner, LockMenuButton } from "@/components/review/LockControls"
import { usePageErrors } from "@/hooks/usePageErrors"
import { NavIcon } from "@/layout/navIcons"
import { useT } from "@/lib/i18n"
import { STUDY_STATUS_COLORS } from "@/lib/studyStatus"
import { keepInputOnFailure } from "@/lib/visit"
import type { StudyStatus } from "@/types/lifecycle"
import type { LockMenuProps } from "@/types/review"

// url が null: 版の詳細を開けない人（施設に限った付与。DS-03 11 章）には名前だけ出す
type VersionLink = { label: string; url: string | null } | null
// MCP の読み取りの警告の目安（alert.receive を持つ人だけ。DS-08 7 章）
type ReadWarning = { limit: number; lock_version: number; editable: boolean; url: string }
type Props = {
  study: {
    id: number
    oid: string
    name: string
    status: string
    status_code: StudyStatus
    regulatory_category: string
    blinding: string
    retention_years: number
  }
  latest_draft: VersionLink
  latest_published: VersionLink
  links: { key: string; label: string; url: string }[]
  // 試験全体のフリーズ・ロック（DS-10 6 章）
  locks: LockMenuProps
  read_warning: ReadWarning | null
  roles: MatrixRole[]
  permission_groups: PermissionGroup[]
}

function VersionCell({ version }: { version: VersionLink }) {
  const t = useT()
  if (!version) return <Text c="dimmed">{t("studies.show.none")}</Text>
  if (!version.url) return <Text>{version.label}</Text>
  return (
    <Anchor component={Link} href={version.url}>
      {version.label}
    </Anchor>
  )
}

function ReadWarningCard({ warning }: { warning: ReadWarning }) {
  const t = useT()
  const form = useForm<{ limit: number | string; lock_version: number; reason: string }>({
    limit: warning.limit,
    lock_version: warning.lock_version,
    reason: "",
  })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(warning.url, { preserveScroll: true, preserveState: keepInputOnFailure })
  }
  return (
    <Card withBorder padding="lg" data-testid="read-warning">
      <form onSubmit={submit}>
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("studies.read_warning.title")}
          </Title>
          <Text size="sm" c="dimmed">
            {t("studies.read_warning.hint")}
          </Text>
          <Group align="flex-end">
            <NumberInput
              label={t("studies.read_warning.limit")}
              required
              min={1}
              max={100000}
              allowDecimal={false}
              w={220}
              readOnly={!warning.editable}
              value={form.data.limit}
              onChange={(v) => form.setData("limit", v)}
            />
            {warning.editable && (
              <>
                <TextInput
                  label={t("studies.read_warning.reason")}
                  required
                  minLength={5}
                  maxLength={1000}
                  style={{ flex: 1, minWidth: 240 }}
                  value={form.data.reason}
                  onChange={(e) => form.setData("reason", e.currentTarget.value)}
                />
                <Button type="submit" loading={form.processing}>
                  {t("studies.read_warning.submit")}
                </Button>
              </>
            )}
          </Group>
        </Stack>
      </form>
    </Card>
  )
}

export default function StudiesShow({ study, latest_draft, latest_published, links, locks, read_warning, roles, permission_groups }: Props) {
  const t = useT()
  const errors = usePageErrors()
  return (
    <Stack gap="lg">
      <Head title={`${study.oid} ${study.name}`} />
      <PageHeader
        title={
          <>
            <Badge component="span" variant="outline" color="navy" size="lg" radius="sm" tt="none" className="edc-num" mr={8} style={{ verticalAlign: "0.15em" }} data-testid="study-oid">
              {study.oid}
            </Badge>{" "}
            {study.name}
          </>
        }
        actions={<LockMenuButton menu={locks} />}
      />
      <LockBanner menu={locks} error={errors.locks} />
      <SimpleGrid cols={{ base: 1, md: 2 }} spacing="lg">
        <Card withBorder padding="lg">
          <InfoTable
            rows={[
              {
                label: t("studies.fields.status"),
                value: (
                  <Badge color={STUDY_STATUS_COLORS[study.status_code] ?? "gray"} variant="light" data-testid="study-status">
                    {study.status}
                  </Badge>
                ),
              },
              { label: t("studies.fields.regulatory_category"), value: study.regulatory_category },
              { label: t("studies.fields.blinding"), value: study.blinding },
              { label: t("studies.fields.retention_years"), value: study.retention_years },
              { label: t("studies.show.latest_draft"), value: <VersionCell version={latest_draft} /> },
              { label: t("studies.show.latest_published"), value: <VersionCell version={latest_published} /> },
            ]}
          />
        </Card>
        <Card withBorder padding="sm">
          <Stack gap={2} data-testid="study-links">
            {links.map((link) => (
              <NavLink
                key={link.key}
                component={Link}
                href={link.url}
                label={link.label}
                leftSection={<NavIcon name={link.key} />}
                rightSection={<IconChevronRight size={14} stroke={1.6} />}
                style={{ borderRadius: "var(--mantine-radius-sm)" }}
                data-testid={`study-link-${link.key}`}
              />
            ))}
          </Stack>
        </Card>
      </SimpleGrid>
      {read_warning && <ReadWarningCard key={read_warning.lock_version} warning={read_warning} />}
      <Card withBorder padding="lg">
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("studies.show.roles")}
          </Title>
          <Text size="sm" c="dimmed">
            {t("studies.show.roles_hint")}
            <br />
            {t("studies.show.roles_hover")}
          </Text>
          <RoleMatrix roles={roles} groups={permission_groups} />
        </Stack>
      </Card>
    </Stack>
  )
}
