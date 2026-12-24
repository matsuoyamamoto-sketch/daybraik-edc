// 医療機関の辞書（DS-04 21 章。管理者権限 institution.manage）: 今の辞書、取り込んだ辞書（入れ替え待ち）と今の辞書との増減・
// 入れ替えと取り消し、CSV の取り込み（入れ替え待ちの辞書がないときだけ）、取り込みの記録、出典（公共データ利用規約）
import { useForm } from "@inertiajs/react"
import { Alert, Badge, Button, Card, FileInput, Group, List, SimpleGrid, Stack, Table, Text, Title } from "@mantine/core"
import { IconFileSpreadsheet } from "@tabler/icons-react"
import type { FormEvent } from "react"
import InfoTable from "@/components/InfoTable"
import InstitutionSources, { type InstitutionSource } from "@/components/InstitutionSources"
import PageHeader from "@/components/PageHeader"
import PostButton from "@/components/PostButton"
import { useT } from "@/lib/i18n"

export type ImportRecord = {
  id: number
  status: "staged" | "applied" | "superseded" | "discarded"
  status_label: string
  file_name: string
  file_sha256: string
  row_count: number
  hospital_count: number
  name_en_count: number
  code_as_of: string
  name_en_as_of: string | null
  staged: string
  decided: string | null
  superseded_at: string | null
}
type Entry = {
  code: string
  name_ja: string
  name_en: string | null
  kind: "hospital" | "clinic"
  prefecture: string | null
  address: string
  old_name_ja?: string
  old_name_en?: string | null
}
type DiffPart = { count: number; samples: Entry[] }
type Props = {
  current: ImportRecord | null
  staged: (ImportRecord & { diff: { added: DiffPart; removed: DiffPart; changed: DiffPart }; urls: { apply: string; discard: string } }) | null
  history: ImportRecord[]
  file_errors: { line: number; message: string }[]
  columns: string[]
  sources: InstitutionSource[]
  urls: { upload: string }
}

const STATUS_COLOR: Record<ImportRecord["status"], string> = { staged: "yellow", applied: "green", superseded: "gray", discarded: "gray" }

export default function AdminInstitutions({ current, staged, history, file_errors, columns, sources, urls }: Props) {
  const t = useT()
  return (
    <Stack gap="md" maw={1100}>
      <PageHeader title={t("institutions.admin.title")} description={t("institutions.admin.intro")} />
      <Card withBorder padding="lg">
        <Stack gap="sm">
          <Title order={3} size="h4">{t("institutions.admin.current")}</Title>
          {current ? <ImportInfo record={current} /> : <Text size="sm" c="dimmed">{t("institutions.admin.no_current")}</Text>}
        </Stack>
      </Card>
      {staged ? <StagedCard staged={staged} /> : <UploadCard columns={columns} url={urls.upload} errors={file_errors} />}
      <Card withBorder padding={0}>
        <Stack gap={0}>
          <Title order={3} size="h4" p="md">
            {t("institutions.admin.history")}
          </Title>
          {history.length === 0 ? (
            <Text size="sm" c="dimmed" px="md" pb="md">
              {t("institutions.admin.no_history")}
            </Text>
          ) : (
            <HistoryTable history={history} />
          )}
        </Stack>
      </Card>
      <InstitutionSources sources={sources} />
    </Stack>
  )
}

function ImportInfo({ record }: { record: ImportRecord }) {
  const t = useT()
  const f = (key: string) => t(`institutions.admin.fields.${key}`)
  return (
    <InfoTable
      rows={[
        { label: f("code_as_of"), value: record.code_as_of },
        { label: f("name_en_as_of"), value: record.name_en_as_of ?? "—" },
        { label: f("row_count"), value: record.row_count.toLocaleString() },
        { label: f("hospital_count"), value: record.hospital_count.toLocaleString() },
        { label: f("name_en_count"), value: record.name_en_count.toLocaleString() },
        { label: f("file_name"), value: record.file_name },
        { label: f("file_sha256"), value: <Text size="xs" ff="monospace">{record.file_sha256}</Text> },
        { label: f("staged"), value: record.staged },
        ...(record.decided ? [{ label: f("decided"), value: record.decided }] : []),
      ]}
    />
  )
}

function StagedCard({ staged }: { staged: NonNullable<Props["staged"]> }) {
  const t = useT()
  const parts = [
    ["added", staged.diff.added],
    ["removed", staged.diff.removed],
    ["changed", staged.diff.changed],
  ] as const
  return (
    <Card withBorder padding="lg" data-testid="staged">
      <Stack gap="sm">
        <Title order={3} size="h4">{t("institutions.admin.staged_title")}</Title>
        <Text size="sm">{t("institutions.admin.staged_help")}</Text>
        <ImportInfo record={staged} />
        <Title order={4} size="h5">{t("institutions.admin.diff_title")}</Title>
        <SimpleGrid cols={{ base: 1, md: 3 }}>
          {parts.map(([key, part]) => (
            <Card key={key} withBorder padding="sm" data-testid={`diff-${key}`}>
              <Stack gap={6}>
                <Group justify="space-between">
                  <Text fw={600}>{t(`institutions.admin.diff_${key}`)}</Text>
                  <Text fw={600} className="edc-num">
                    {part.count.toLocaleString()}
                  </Text>
                </Group>
                {part.samples.length === 0 ? (
                  <Text size="xs" c="dimmed">
                    {t("institutions.admin.diff_none")}
                  </Text>
                ) : (
                  <>
                    <Text size="xs" c="dimmed">
                      {t("institutions.admin.diff_samples")}
                    </Text>
                    {part.samples.map((e) => (
                      <Text key={e.code} size="xs">
                        <Text span ff="monospace" size="xs">
                          {e.code}
                        </Text>{" "}
                        {e.name_ja}
                        {e.old_name_ja !== undefined && e.old_name_ja !== e.name_ja && (
                          <Text span c="dimmed" size="xs">
                            {" "}
                            {t("common.paren", { text: t("institutions.admin.changed_from", { name: e.old_name_ja }) })}
                          </Text>
                        )}
                      </Text>
                    ))}
                  </>
                )}
              </Stack>
            </Card>
          ))}
        </SimpleGrid>
        <Group gap="xs">
          <PostButton
            url={staged.urls.apply}
            size="sm"
            variant="filled"
            confirm={{
              title: t("institutions.admin.apply_title"),
              body: t("institutions.admin.apply_body", { count: staged.row_count.toLocaleString(), as_of: staged.code_as_of }),
              ok: t("institutions.admin.apply"),
              cancel: t("common.cancel"),
            }}
          >
            {t("institutions.admin.apply")}
          </PostButton>
          <PostButton
            url={staged.urls.discard}
            size="sm"
            variant="default"
            confirm={{
              title: t("institutions.admin.discard_title"),
              body: t("institutions.admin.discard_body"),
              ok: t("institutions.admin.discard"),
              cancel: t("common.cancel"),
            }}
          >
            {t("institutions.admin.discard")}
          </PostButton>
        </Group>
      </Stack>
    </Card>
  )
}

function UploadCard({ columns, url, errors }: { columns: string[]; url: string; errors: Props["file_errors"] }) {
  const t = useT()
  const form = useForm({ institution_file: null as File | null })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(url, { preserveState: true })
  }
  return (
    <Card withBorder padding="lg">
      <form onSubmit={submit}>
        <Stack gap="sm">
          <Title order={3} size="h4">{t("institutions.admin.upload_title")}</Title>
          <Text size="sm">{t("institutions.admin.upload_help")}</Text>
          <Text size="xs" c="dimmed" ff="monospace">
            {t("institutions.admin.columns", { columns: columns.join(",") })}
          </Text>
          {errors.length > 0 && (
            <Alert color="red" title={t("institutions.admin.file_errors_title", { count: errors.length })} data-testid="file-errors">
              <List size="sm">
                {errors.map((e, i) => (
                  <List.Item key={`${e.line}-${i}`}>
                    {e.line > 0 && `${t("institutions.admin.line", { line: e.line })}: `}
                    {e.message}
                  </List.Item>
                ))}
              </List>
            </Alert>
          )}
          <FileInput
            label={t("institutions.admin.file")}
            accept=".csv"
            required
            clearable
            leftSection={<IconFileSpreadsheet size={16} />}
            value={form.data.institution_file}
            onChange={(f) => form.setData("institution_file", f)}
            maw={480}
          />
          <div>
            <Button type="submit" loading={form.processing}>
              {t("institutions.admin.upload")}
            </Button>
          </div>
        </Stack>
      </form>
    </Card>
  )
}

function HistoryTable({ history }: { history: ImportRecord[] }) {
  const t = useT()
  const f = (key: string) => t(`institutions.admin.fields.${key}`)
  return (
    <Table.ScrollContainer minWidth={900}>
      <Table verticalSpacing="xs" horizontalSpacing="md" className="edc-badge-full" data-testid="history">
        <Table.Thead>
          <Table.Tr>
            <Table.Th>{f("status")}</Table.Th>
            <Table.Th>{f("code_as_of")}</Table.Th>
            <Table.Th className="edc-num">{f("row_count")}</Table.Th>
            <Table.Th>{f("file_name")}</Table.Th>
            <Table.Th>{f("staged")}</Table.Th>
            <Table.Th>{f("decided")}</Table.Th>
          </Table.Tr>
        </Table.Thead>
        <Table.Tbody>
          {history.map((r) => (
            <Table.Tr key={r.id}>
              <Table.Td>
                <Badge variant="light" color={STATUS_COLOR[r.status]}>
                  {r.status_label}
                </Badge>
              </Table.Td>
              <Table.Td>{r.code_as_of}</Table.Td>
              <Table.Td className="edc-num">{r.row_count.toLocaleString()}</Table.Td>
              <Table.Td>
                <Text size="sm">{r.file_name}</Text>
                <Text size="xs" c="dimmed" ff="monospace" title={r.file_sha256}>
                  {r.file_sha256.slice(0, 16)}…
                </Text>
              </Table.Td>
              <Table.Td>{r.staged}</Table.Td>
              <Table.Td>{r.decided ?? "—"}</Table.Td>
            </Table.Tr>
          ))}
        </Table.Tbody>
      </Table>
    </Table.ScrollContainer>
  )
}
