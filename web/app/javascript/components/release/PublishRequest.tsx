// 公開の申請の内容と承認（DS-11 7.1 の 6。ユーザーの決定 2026-12-11: 既存の「申請」の画面で出す）。パッケージ・申請者と作成者・
// UAT の試行とレビュー・変更の一覧・フォームごとの影響・ロールの変更と「承認すると直ちに付け替えが始まる」の警告。
// 承認は DS-10 と同じ再認証のダイアログ（SignDialog）で電子署名する。却下は申請の画面の決定の欄（理由 5 文字以上）
import { Alert, Button, Card, Code, List, Stack, Table, Text, Textarea, Title } from "@mantine/core"
import { IconAlertTriangle, IconSend, IconSignature } from "@tabler/icons-react"
import { useState } from "react"
import ChangesTable, { type ChangeRow } from "@/components/ChangesTable"
import InfoTable from "@/components/InfoTable"
import PostButton from "@/components/PostButton"
import SignDialog from "@/components/review/SignDialog"
import { useT } from "@/lib/i18n"

type ImpactForm = { form_oid: string; migration: string | null; forms: number; subjects: number; frozen: number; locked: number }
export type Publish = {
  package: string
  version_label: string
  base_label: string | null
  uat: string
  protocol_version: string
  requested_by: string
  requested_at: string
  authors: string
  note: string
  uat_trial: string | null
  reviews: string
  documents: string
  changes: ChangeRow[]
  impact_total: Record<string, number | boolean>
  impact_forms: ImpactForm[]
  access: string[]
  manifest_sha256: string
  key_id: string
  imported_at: string
  approval: { signer: string; signed_at: string; meaning: string; content_sha256: string; comment: string | null } | null
  migration: { done: number; total: number } | null
  // UAT への結果の知らせ（DS-11 9 章。2026-12-13）。決まった申請だけ。送れていなければ送り直しのボタン
  result_notice: { sent: boolean; sent_at: string | null; storage_key: string | null; resend_url: string | null } | null
  sod: boolean
  sign: { url: string; meaning: string; signer_name: string; first_reauth: boolean; target: string } | null
}

export default function PublishRequest({ publish: p }: { publish: Publish }) {
  const t = useT()
  const [opened, setOpened] = useState(false)
  const [comment, setComment] = useState("")
  const total = p.impact_total
  const none = t("release.page.none")
  return (
    <Stack gap="lg">
      <Card withBorder padding="lg" maw={1100}>
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("release.publish_page.title")}
          </Title>
          <InfoTable
            rows={[
              { label: t("release.publish_page.package"), value: <Code data-testid="publish-package">{p.package}</Code> },
              { label: t("release.publish_page.version_label"), value: <b data-testid="publish-label">{p.version_label}</b> },
              { label: t("release.publish_page.base_label"), value: p.base_label ?? none },
              { label: t("release.publish_page.uat"), value: p.uat },
              { label: t("release.publish_page.protocol_version"), value: p.protocol_version },
              { label: t("release.publish_page.requested_by"), value: `${p.requested_by}${t("common.paren", { text: p.requested_at })}` },
              { label: t("release.publish_page.authors"), value: p.authors },
              { label: t("release.publish_page.note"), value: <Text style={{ whiteSpace: "pre-wrap" }}>{p.note}</Text> },
              { label: t("release.publish_page.uat_trial"), value: p.uat_trial ?? none },
              { label: t("release.publish_page.reviews"), value: p.reviews },
              { label: t("release.publish_page.documents"), value: p.documents },
              { label: t("release.publish_page.manifest_sha256"), value: <Code>{p.manifest_sha256}</Code> },
              { label: t("release.publish_page.key_id"), value: <Code>{p.key_id}</Code> },
              { label: t("release.publish_page.imported_at"), value: p.imported_at },
            ]}
          />
        </Stack>
      </Card>
      <Card withBorder padding="lg">
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("release.publish_page.changes")}
          </Title>
          <ChangesTable rows={p.changes} />
        </Stack>
      </Card>
      <Card withBorder padding="lg" maw={1100}>
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("release.publish_page.impact")}
          </Title>
          <Text data-testid="publish-impact">
            {t("release.publish_page.impact_total", {
              forms: Number(total.changed_forms ?? 0),
              subjects: Number(total.changed_subjects ?? 0),
              frozen: Number(total.frozen ?? 0),
              locked: Number(total.locked ?? 0),
              all_forms: Number(total.study_forms ?? 0),
              all_subjects: Number(total.study_subjects ?? 0),
            })}
          </Text>
          {p.impact_forms.length > 0 && (
            <Table verticalSpacing={4} maw={760}>
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>{t("release.publish_page.col_form")}</Table.Th>
                  <Table.Th>{t("release.publish_page.col_migration")}</Table.Th>
                  <Table.Th ta="right">{t("release.publish_page.col_forms")}</Table.Th>
                  <Table.Th ta="right">{t("release.publish_page.col_subjects")}</Table.Th>
                  <Table.Th ta="right">{t("release.publish_page.col_frozen")}</Table.Th>
                  <Table.Th ta="right">{t("release.publish_page.col_locked")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody className="edc-num">
                {p.impact_forms.map((f) => (
                  <Table.Tr key={f.form_oid}>
                    <Table.Td>
                      <Code>{f.form_oid}</Code>
                    </Table.Td>
                    <Table.Td>{f.migration ?? ""}</Table.Td>
                    <Table.Td ta="right">{f.forms}</Table.Td>
                    <Table.Td ta="right">{f.subjects}</Table.Td>
                    <Table.Td ta="right">{f.frozen}</Table.Td>
                    <Table.Td ta="right">{f.locked}</Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          )}
          {p.access.length > 0 && (
            <>
              <Text fw={600}>{t("release.publish_page.access")}</Text>
              <List size="sm">
                {p.access.map((a) => (
                  <List.Item key={a}>{a}</List.Item>
                ))}
              </List>
            </>
          )}
        </Stack>
      </Card>
      {p.approval && (
        <Card withBorder padding="lg" maw={1100} data-testid="publish-approval">
          <Stack gap="sm">
            <Title order={3} size="h4">
              {t("release.publish_page.approval")}
            </Title>
            <InfoTable
              rows={[
                { label: t("release.publish_page.signer"), value: p.approval.signer },
                { label: t("release.publish_page.signed_at"), value: p.approval.signed_at },
                { label: t("release.publish_page.meaning"), value: p.approval.meaning },
                { label: t("release.publish_page.content_sha256"), value: <Code>{p.approval.content_sha256}</Code> },
                { label: t("release.publish_page.approval_comment"), value: p.approval.comment ?? "-" },
              ]}
            />
            {p.migration && (
              <Text size="sm" c={p.migration.done < p.migration.total ? "orange.8" : "dimmed"} data-testid="publish-migration">
                {t("release.publish_page.migration", { done: p.migration.done, total: p.migration.total })}
              </Text>
            )}
          </Stack>
        </Card>
      )}
      {p.result_notice && (
        <Card withBorder padding="lg" maw={1100} data-testid="publish-result-notice">
          <Stack gap="xs">
            <Title order={3} size="h4">
              {t("release.result_notice.title")}
            </Title>
            {p.result_notice.sent ? (
              <Text size="sm" data-testid="publish-result-notice-sent">
                {t("release.result_notice.sent_at", { at: p.result_notice.sent_at ?? "", key: p.result_notice.storage_key ?? "" })}
              </Text>
            ) : (
              <>
                <Text size="sm" c="orange.8">
                  {t("release.result_notice.not_sent")}
                </Text>
                {p.result_notice.resend_url && (
                  <div>
                    <PostButton url={p.result_notice.resend_url} leftSection={<IconSend size={14} />} data-testid="publish-result-resend">
                      {t("release.result_notice.resend")}
                    </PostButton>
                  </div>
                )}
              </>
            )}
          </Stack>
        </Card>
      )}
      {p.sod && (
        <Alert color="orange" variant="light" icon={<IconAlertTriangle size={18} />} maw={1100} data-testid="publish-sod">
          {t("release.publish_page.sod")}
        </Alert>
      )}
      {p.sign && (
        <Card withBorder padding="lg" maw={1100}>
          <Stack gap="sm">
            <Alert color="orange" variant="light" icon={<IconAlertTriangle size={18} />}>
              {t("release.publish_page.warning")}
            </Alert>
            <Textarea
              label={t("release.publish_page.approval_comment")}
              maxLength={1000}
              autosize
              minRows={2}
              value={comment}
              onChange={(e) => setComment(e.currentTarget.value)}
            />
            <div>
              <Button color="indigo" leftSection={<IconSignature size={16} />} onClick={() => setOpened(true)} data-testid="publish-approve">
                {t("release.publish_page.approve")}
              </Button>
            </div>
          </Stack>
          <SignDialog
            opened={opened}
            onClose={() => setOpened(false)}
            url={p.sign.url}
            targets={[{ id: 1, label: p.sign.target }]}
            meaning={p.sign.meaning}
            signerName={p.sign.signer_name}
            firstReauth={p.sign.first_reauth}
            extra={{ comment }}
            title={t("release.publish_page.sign_title")}
            submitLabel={t("release.publish_page.sign_submit")}
            notes={
              <Text size="sm" c="orange.8">
                {t("release.publish_page.warning")}
              </Text>
            }
          />
        </Card>
      )}
    </Stack>
  )
}
