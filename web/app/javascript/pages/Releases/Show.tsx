// リリースの画面（DS-11 5〜11 章。ユーザーの決定 2026-12-11）。上から: 今の版 → 前提条件と変更の数 → 説明と「申請して送付」→
// 送付したパッケージの結果の記録 → 版の履歴（承認者・移行の状態）・自動計算をやり直していないフォーム。
// 本番の結果は、本番の結果の知らせを UAT のシステムが記録する（2026-12-13 のユーザーの選択。DS-11 決定 10 を変更）。送付の後は
// 「結果を待っています」を出し、開いている画面が 15 秒ごとに読み直す（読み直すたびにサーバが知らせを記録し、届けば表示が
// 変わる。押すボタンは置かない。同じ日のユーザーの選択。隠れているタブでは読み直さない）。手で記録する欄は
// 「本番から結果が届かないとき」の中にたたむ。手で記録する欄は、本番の申請の画面で結果を確かめたことの印を付けるまで押せない
// （本番の承認の前に記録してしまうことが段階 13 の確かめで続いたため。同じ日のユーザーの選択。サーバも確かめる）
// 本番では申請・結果の記録の欄を出さず、公開の申請（承認は「申請」の画面）と移行の状態を並べる
import { Link, router, useForm } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Checkbox, Code, Collapse, Group, SegmentedControl, Stack, Table, Text, TextInput, Textarea, Title } from "@mantine/core"
import { IconAlertTriangle, IconCheck, IconHourglass, IconSend, IconX } from "@tabler/icons-react"
import { useEffect, useState, type FormEvent } from "react"
import ChangesTable, { type ChangeRow } from "@/components/ChangesTable"
import InfoTable from "@/components/InfoTable"
import PageHeader from "@/components/PageHeader"
import PostButton from "@/components/PostButton"
import { useT } from "@/lib/i18n"
import { REQUEST_COLORS } from "../ChangeRequests/Index"

// caution: 満たしているが注意を出す（UAT の試行が 0 件の評価。申請は止めない）
type Precondition = { name: string; label: string; ok: boolean; caution?: boolean; detail: string }
type Plan = {
  uat: string | null
  expected_label: string | null
  base_label: string | null
  applicable: boolean
  breaking: boolean
  recheck: boolean
  preconditions: Precondition[]
  counts: { migration: string; count: number }[]
  changes: ChangeRow[]
}
type Package = {
  package_no: string
  expected_label: string
  base_label: string | null
  uat: string
  note: string
  requested_by: string
  authors: string
  created_at: string
  channel: string
  sent: boolean
  sent_at: string | null
  storage_key: string | null
  manifest_sha256: string | null
  key_id: string | null
  changes: number
  urls: { resend: string; record: string }
}
type PastPackage = {
  package_no: string
  expected_label: string
  result: string
  result_code: string
  recorded_at: string
  comment: string | null
  source: string
  source_code: "receipt" | "manual"
}
type PublishRequest = {
  label: string
  url: string
  status: string
  status_code: string
  version_label: string
  package: string
  requested_by: string
  requested_at: string
}
type HeldForm = { id: number; subject_no: string; event: string; form_oid: string; level: string; url: string }
type HistoryRow = {
  label: string
  kind: string
  created_at: string
  change_reason: string
  created_by: string
  draft: string | null
  package: string | null
  requested_by: string | null
  authors: string
  approver: string | null
  approved_at: string | null
  migrations: string
}
type Props = {
  study: { id: number; oid: string }
  production: boolean
  env_label: string
  versions: { draft: string | null; uat: string | null; published: string | null }
  plan: Plan | null
  package: Package | null
  packages: PastPackage[] | null
  requests: PublishRequest[] | null
  migration: { label: string; done: number; total: number } | null
  held: { count: number; forms: HeldForm[] }
  history: HistoryRow[]
  can_request: boolean
  urls: { build: string; versions: string; requests: string }
}

function PlanCard({ plan, canRequest, hasPackage, url }: { plan: Plan; canRequest: boolean; hasPackage: boolean; url: string }) {
  const t = useT()
  const [open, setOpen] = useState(false)
  const form = useForm({ note: "" })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(url, { preserveScroll: true, preserveState: true })
  }
  const total = plan.changes.length
  return (
    <Card withBorder padding="lg" maw={1100}>
      <Stack gap="sm">
        <Title order={3} size="h4">
          {t("release.page.plan")}
        </Title>
        {plan.expected_label && (
          <Text fw={600} data-testid="release-expected">
            {t("release.page.expected", { label: plan.expected_label, base: plan.base_label ?? t("release.page.none") })}
          </Text>
        )}
        <Table verticalSpacing={6} data-testid="release-preconditions">
          <Table.Tbody>
            {plan.preconditions.map((p) => (
              <Table.Tr key={p.name} data-ok={p.ok ? "1" : "0"} data-caution={p.caution ? "1" : undefined}>
                <Table.Td w={36}>
                  {!p.ok ? (
                    <IconX size={18} color="var(--mantine-color-red-7)" />
                  ) : p.caution ? (
                    <IconAlertTriangle size={18} color="var(--mantine-color-orange-7)" />
                  ) : (
                    <IconCheck size={18} color="var(--mantine-color-teal-7)" />
                  )}
                </Table.Td>
                <Table.Td w={260} fw={600}>
                  {p.label}
                </Table.Td>
                <Table.Td c={p.caution ? "orange.8" : undefined}>{p.detail}</Table.Td>
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
        <Group gap="xs">
          <Text size="sm" fw={600}>
            {t("release.page.counts", { n: total })}
          </Text>
          {plan.counts.map((c) => (
            <Badge key={c.migration} variant="light" color="gray">
              {c.migration} {c.count}
            </Badge>
          ))}
          {total > 0 && (
            <Anchor size="sm" component="button" type="button" onClick={() => setOpen((v) => !v)}>
              {t("release.page.show_changes")}
            </Anchor>
          )}
        </Group>
        <Collapse expanded={open}>
          <ChangesTable rows={plan.changes} />
        </Collapse>
        {plan.recheck && (
          <Text size="sm" c="orange.8">
            {t("release.page.recheck")}
          </Text>
        )}
        {plan.breaking && (
          <Alert color="red" variant="light" icon={<IconAlertTriangle size={18} />}>
            {t("release.page.breaking")}
          </Alert>
        )}
        {!hasPackage && (
          <form onSubmit={submit}>
            <Stack gap="sm" mt="sm">
              <Title order={4} size="h5">
                {t("release.page.build")}
              </Title>
              <Textarea
                label={t("release.page.note")}
                required
                minLength={5}
                maxLength={1000}
                autosize
                minRows={2}
                value={form.data.note}
                onChange={(e) => form.setData("note", e.currentTarget.value)}
                disabled={!canRequest || !plan.applicable}
                data-testid="release-note"
              />
              <Group>
                <Button type="submit" leftSection={<IconSend size={16} />} loading={form.processing} disabled={!canRequest || !plan.applicable || plan.breaking} data-testid="release-submit">
                  {t("release.page.submit")}
                </Button>
                {!canRequest ? (
                  <Text size="sm" c="dimmed">
                    {t("release.page.no_permission")}
                  </Text>
                ) : (
                  !plan.applicable && (
                    <Text size="sm" c="dimmed">
                      {t("release.page.cannot_request")}
                    </Text>
                  )
                )}
              </Group>
            </Stack>
          </form>
        )}
      </Stack>
    </Card>
  )
}

// 本番の結果を待つ間に画面を読み直す間隔
export const RESULT_POLL_MS = 15_000

function PackageCard({ pkg, canRequest }: { pkg: Package; canRequest: boolean }) {
  const t = useT()
  const form = useForm({ result: "published", confirm_package: "", confirmed: false, label: "", comment: "" })
  const [fallback, setFallback] = useState(false)
  useEffect(() => {
    if (!pkg.sent) return
    const id = window.setInterval(() => {
      if (!document.hidden) router.reload()
    }, RESULT_POLL_MS)
    return () => window.clearInterval(id)
  }, [pkg.sent, pkg.package_no])
  const submit = (e: FormEvent) => {
    e.preventDefault()
    if (!form.data.confirmed) return
    form.post(pkg.urls.record, { preserveScroll: true, preserveState: true })
  }
  const published = form.data.result === "published"
  return (
    <Card withBorder padding="lg" maw={1100} data-testid="release-package">
      <Stack gap="sm">
        <Title order={3} size="h4">
          {t("release.page.package")}
        </Title>
        <InfoTable
          rows={[
            { label: t("release.page.package_no"), value: <Code data-testid="release-package-no">{pkg.package_no}</Code> },
            { label: t("release.page.expected_label"), value: <b data-testid="release-package-label">{pkg.expected_label}</b> },
            { label: t("release.page.uat"), value: pkg.uat },
            { label: t("release.page.requested_by"), value: `${pkg.requested_by}${t("common.paren", { text: pkg.channel })} ${pkg.created_at}` },
            { label: t("release.page.authors"), value: pkg.authors },
            { label: t("release.page.note"), value: <Text style={{ whiteSpace: "pre-wrap" }}>{pkg.note}</Text> },
            {
              label: t("release.page.sent_at"),
              value: pkg.sent ? (
                pkg.sent_at
              ) : (
                <Group gap="sm">
                  <Text c="red.8">{t("release.page.not_sent")}</Text>
                  {canRequest && (
                    <PostButton url={pkg.urls.resend} leftSection={<IconSend size={14} />}>
                      {t("release.page.resend")}
                    </PostButton>
                  )}
                </Group>
              ),
            },
            ...(pkg.sent
              ? [
                  { label: t("release.page.storage_key"), value: <Code>{pkg.storage_key}</Code> },
                  { label: t("release.page.manifest_sha256"), value: <Code>{pkg.manifest_sha256}</Code> },
                  { label: t("release.page.key_id"), value: <Code>{pkg.key_id}</Code> },
                ]
              : []),
          ]}
        />
        {pkg.sent && (
          <Alert color="blue" icon={<IconHourglass size={16} />} data-testid="release-waiting">
            <Text size="sm">{t("release.page.waiting")}</Text>
          </Alert>
        )}
        {canRequest && (
          <Anchor size="sm" component="button" type="button" onClick={() => setFallback((v) => !v)} data-testid="release-fallback">
            {t("release.page.fallback")}
          </Anchor>
        )}
        {canRequest && (
          <Collapse expanded={fallback}>
            <form onSubmit={submit}>
              <Stack gap="sm" mt="sm">
                <Title order={4} size="h5">
                  {t("release.page.record_title")}
                </Title>
                <Alert color="yellow" icon={<IconAlertTriangle size={16} />} data-testid="release-record-hint">
                  {t("release.page.record_hint")}
                </Alert>
                <SegmentedControl
                  value={form.data.result}
                  onChange={(v) => form.setData((d) => ({ ...d, result: v, confirmed: false }))}
                  data={[
                    { value: "published", label: t("release.results.published") },
                    { value: "rejected", label: t("release.results.rejected") },
                  ]}
                  w="fit-content"
                  data-testid="release-result"
                />
                <TextInput
                  label={t("release.page.confirm_package")}
                  required
                  value={form.data.confirm_package}
                  onChange={(e) => form.setData("confirm_package", e.currentTarget.value)}
                  data-testid="release-confirm-package"
                />
                {published && (
                  <TextInput
                    label={t("release.page.label")}
                    required
                    placeholder="v1.0"
                    maw={200}
                    value={form.data.label}
                    onChange={(e) => form.setData("label", e.currentTarget.value)}
                    data-testid="release-label"
                  />
                )}
                <Textarea
                  label={t("release.page.comment")}
                  maxLength={1000}
                  autosize
                  minRows={2}
                  value={form.data.comment}
                  onChange={(e) => form.setData("comment", e.currentTarget.value)}
                />
                <Checkbox
                  label={t(published ? "release.page.record_confirm_published" : "release.page.record_confirm_rejected")}
                  checked={form.data.confirmed}
                  onChange={(e) => form.setData("confirmed", e.currentTarget.checked)}
                  data-testid="release-record-confirmed"
                />
                <div>
                  <Button
                    type="submit"
                    color={published ? "teal" : "red"}
                    variant={published ? "filled" : "light"}
                    loading={form.processing}
                    disabled={!form.data.confirmed || (published && !pkg.sent)}
                    data-testid="release-record"
                  >
                    {t("release.page.record")}
                  </Button>
                </div>
              </Stack>
            </form>
          </Collapse>
        )}
      </Stack>
    </Card>
  )
}

export default function ReleasesShow({ study, production, env_label, versions, plan, package: pkg, packages, requests, migration, held, history, can_request, urls }: Props) {
  const t = useT()
  const none = t("release.page.none")
  return (
    <Stack gap="lg">
      <PageHeader title={t("release.page.title", { oid: study.oid })} />
      <Text size="sm" c="dimmed" maw={1100}>
        {t("release.page.env", { env: env_label })} — {production ? t("release.page.intro_production") : t("release.page.intro")}
      </Text>
      <Card withBorder padding="lg" maw={1100}>
        <Stack gap="xs">
          <Title order={3} size="h4">
            {t("release.page.versions")}
          </Title>
          <Group gap="xl" data-testid="release-versions">
            {!production && (
              <Text>
                {t("release.page.draft")}: <b>{versions.draft ?? none}</b>
              </Text>
            )}
            {!production && (
              <Text>
                {t("release.page.uat")}: <b>{versions.uat ?? none}</b>
              </Text>
            )}
            <Text>
              {t("release.page.published")}: <b data-testid="release-published">{versions.published ?? none}</b>
            </Text>
            <Anchor component={Link} href={urls.versions} size="sm">
              {t("nav.versions")}
            </Anchor>
          </Group>
          {migration && migration.total > 0 && (
            <Text size="sm" c={migration.done < migration.total ? "orange.8" : "dimmed"} data-testid="release-migration">
              {t("release.page.migration", { label: migration.label, done: migration.done, total: migration.total })}
            </Text>
          )}
        </Stack>
      </Card>
      {plan && <PlanCard plan={plan} canRequest={can_request} hasPackage={pkg !== null} url={urls.build} />}
      {pkg && <PackageCard pkg={pkg} canRequest={can_request} />}
      {requests && (
        <Card withBorder padding="lg" maw={1100}>
          <Stack gap="sm">
            <Title order={3} size="h4">
              {t("release.page.requests")}
            </Title>
            {requests.length === 0 ? (
              <Text c="dimmed">{t("release.page.no_requests")}</Text>
            ) : (
              <Table verticalSpacing={6} data-testid="release-requests">
                <Table.Thead>
                  <Table.Tr>
                    <Table.Th>{t("release.page.col_label")}</Table.Th>
                    <Table.Th>{t("release.page.col_package")}</Table.Th>
                    <Table.Th>{t("release.page.requested_by")}</Table.Th>
                    <Table.Th>{t("release.page.col_requested_at")}</Table.Th>
                    <Table.Th>{t("release.page.col_status")}</Table.Th>
                  </Table.Tr>
                </Table.Thead>
                <Table.Tbody>
                  {requests.map((r) => (
                    <Table.Tr key={r.label}>
                      <Table.Td>
                        <Anchor component={Link} href={r.url}>
                          {r.label} {r.version_label}
                        </Anchor>
                      </Table.Td>
                      <Table.Td>
                        <Code>{r.package}</Code>
                      </Table.Td>
                      <Table.Td>{r.requested_by}</Table.Td>
                      <Table.Td>{r.requested_at}</Table.Td>
                      <Table.Td>
                        <Badge variant="light" color={REQUEST_COLORS[r.status_code] ?? "gray"}>
                          {r.status}
                        </Badge>
                      </Table.Td>
                    </Table.Tr>
                  ))}
                </Table.Tbody>
              </Table>
            )}
          </Stack>
        </Card>
      )}
      <Card withBorder padding="lg" maw={1100}>
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("release.page.held")}
          </Title>
          <Text size="sm" c="dimmed">
            {t("release.page.held_hint")}
          </Text>
          {held.count === 0 ? (
            <Text data-testid="release-held-none">{t("release.page.held_none")}</Text>
          ) : held.forms.length === 0 ? (
            <Text>{t("release.page.held_count", { n: held.count })}</Text>
          ) : (
            <Table verticalSpacing={4} data-testid="release-held">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>{t("release.page.col_subject")}</Table.Th>
                  <Table.Th>{t("release.page.col_event")}</Table.Th>
                  <Table.Th>{t("release.page.col_form")}</Table.Th>
                  <Table.Th>{t("release.page.col_level")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {held.forms.map((f) => (
                  <Table.Tr key={f.id}>
                    <Table.Td>{f.subject_no}</Table.Td>
                    <Table.Td>{f.event}</Table.Td>
                    <Table.Td>
                      <Anchor component={Link} href={f.url}>
                        {f.form_oid}
                      </Anchor>
                    </Table.Td>
                    <Table.Td>{f.level}</Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          )}
        </Stack>
      </Card>
      {packages && packages.length > 0 && (
        <Card withBorder padding="lg" maw={1100}>
          <Stack gap="sm">
            <Title order={3} size="h4">
              {t("release.page.past")}
            </Title>
            <Table verticalSpacing={4} data-testid="release-past">
              <Table.Tbody>
                {packages.map((p) => (
                  <Table.Tr key={p.package_no}>
                    <Table.Td>
                      <Code>{p.package_no}</Code>
                    </Table.Td>
                    <Table.Td>{p.expected_label}</Table.Td>
                    <Table.Td>
                      <Badge variant="light" color={p.result_code === "published" ? "teal" : "red"}>
                        {p.result}
                      </Badge>
                    </Table.Td>
                    <Table.Td>{p.recorded_at}</Table.Td>
                    <Table.Td data-testid={`release-past-source-${p.package_no}`}>{p.source}</Table.Td>
                    <Table.Td>{p.comment}</Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Stack>
        </Card>
      )}
      <Card withBorder padding="lg">
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("release.page.history")}
          </Title>
          <Table.ScrollContainer minWidth={1000}>
            <Table verticalSpacing={6} data-testid="release-history">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={80}>{t("release.page.col_label")}</Table.Th>
                  <Table.Th w={90}>{t("release.page.col_kind")}</Table.Th>
                  <Table.Th w={170}>{t("release.page.col_created")}</Table.Th>
                  <Table.Th>{t("release.page.col_reason")}</Table.Th>
                  <Table.Th>{t("release.page.col_package")}</Table.Th>
                  <Table.Th>{t("release.page.col_requested_by")}</Table.Th>
                  <Table.Th>{t("release.page.col_approver")}</Table.Th>
                  <Table.Th w={80}>{t("release.page.col_migrations")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {history.map((h) => (
                  <Table.Tr key={`${h.kind}-${h.label}`}>
                    <Table.Td fw={600}>{h.label}</Table.Td>
                    <Table.Td>{h.kind}</Table.Td>
                    <Table.Td>{h.created_at}</Table.Td>
                    <Table.Td>
                      <Text size="sm" style={{ whiteSpace: "pre-wrap" }}>
                        {h.change_reason}
                      </Text>
                    </Table.Td>
                    <Table.Td>{h.package ? <Code>{h.package}</Code> : (h.draft ?? "")}</Table.Td>
                    <Table.Td>
                      <Text size="sm">{[h.requested_by ?? h.created_by, h.authors].filter((x) => x).join(" / ")}</Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">{h.approver ? `${h.approver} ${h.approved_at ?? ""}` : ""}</Text>
                    </Table.Td>
                    <Table.Td>{h.migrations}</Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
        </Stack>
      </Card>
    </Stack>
  )
}
