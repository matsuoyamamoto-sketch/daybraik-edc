// プロトコル原本（DS-03 9 章）: 一覧・取り出し（検査済みのもの）・取り下げ・登録。登録と取り下げは spec.define
import { useForm } from "@inertiajs/react"
import { Anchor, Button, Card, Code, FileInput, Select, SimpleGrid, Stack, Table, Text, TextInput, Title } from "@mantine/core"
import { IconFileUpload } from "@tabler/icons-react"
import type { FormEvent } from "react"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import ReasonForm from "@/components/ReasonForm"
import { useT } from "@/lib/i18n"

type Option = { value: string; label: string }
type Doc = {
  id: number
  version: string
  kind: string
  date: string | null
  file_name: string
  download_url: string | null
  size: string
  sha256: string
  scan: string
  uploaded_at: string
  uploader: string | null
  withdrawn: string | null
  withdraw_url: string | null
}
type Props = { study: { id: number; oid: string }; documents: Doc[]; upload: { url: string; kinds: Option[] } | null }

function UploadForm({ url, kinds }: { url: string; kinds: Option[] }) {
  const t = useT()
  const form = useForm({ doc_kind: "protocol", protocol_version: "", document_date: "", file: null as File | null })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(url, { preserveState: true, preserveScroll: true, onSuccess: () => form.reset() })
  }
  return (
    <form onSubmit={submit}>
      <Stack gap="md">
        <Title order={3} size="h4">
          {t("protocol_documents.upload_title")}
        </Title>
        <Text size="sm" c="dimmed">
          {t("protocol_documents.upload_hint")}
        </Text>
        <SimpleGrid cols={{ base: 1, sm: 3 }}>
          <Select
            label={t("protocol_documents.kind")}
            data={kinds}
            allowDeselect={false}
            value={form.data.doc_kind}
            onChange={(v) => form.setData("doc_kind", v ?? "protocol")}
          />
          <TextInput
            label={t("protocol_documents.version")}
            required
            maxLength={20}
            value={form.data.protocol_version}
            onChange={(e) => form.setData("protocol_version", e.currentTarget.value)}
          />
          <TextInput
            type="date"
            label={t("protocol_documents.date")}
            value={form.data.document_date}
            onChange={(e) => form.setData("document_date", e.currentTarget.value)}
          />
        </SimpleGrid>
        <FileInput
          label={t("protocol_documents.file")}
          accept=".pdf,.docx"
          required
          clearable
          leftSection={<IconFileUpload size={16} />}
          value={form.data.file}
          onChange={(f) => form.setData("file", f)}
          maw={480}
        />
        <div>
          <Button type="submit" loading={form.processing}>
            {t("protocol_documents.upload_submit")}
          </Button>
        </div>
      </Stack>
    </form>
  )
}

export default function ProtocolDocumentsIndex({ study, documents, upload }: Props) {
  const t = useT()
  return (
    <Stack gap="lg">
      <PageHeader title={t("protocol_documents.title", { oid: study.oid })} />
      <Card withBorder padding={0}>
        {documents.length === 0 ? (
          <EmptyState>
            {t("protocol_documents.none")}
          </EmptyState>
        ) : (
          <Table.ScrollContainer minWidth={1000}>
            <Table verticalSpacing="sm" horizontalSpacing="md" data-testid="protocol-documents">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={70}>{t("protocol_documents.version")}</Table.Th>
                  <Table.Th w={80}>{t("protocol_documents.kind")}</Table.Th>
                  <Table.Th w={110}>{t("protocol_documents.date")}</Table.Th>
                  <Table.Th>{t("protocol_documents.file")}</Table.Th>
                  <Table.Th w={110}>{t("protocol_documents.scan")}</Table.Th>
                  <Table.Th w={170}>{t("protocol_documents.uploaded")}</Table.Th>
                  <Table.Th w={320} />
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {documents.map((d) => (
                  <Table.Tr key={d.id} opacity={d.withdrawn ? 0.6 : 1}>
                    <Table.Td fw={600}>{d.version}</Table.Td>
                    <Table.Td>{d.kind}</Table.Td>
                    <Table.Td>{d.date}</Table.Td>
                    <Table.Td>
                      {/* 取り出しはファイル（Inertia の画面の移動にしない） */}
                      {d.download_url ? <Anchor href={d.download_url}>{d.file_name}</Anchor> : d.file_name}
                      <Text size="xs" c="dimmed">
                        {d.size} SHA-256 <Code>{d.sha256}</Code>
                      </Text>
                    </Table.Td>
                    <Table.Td>{d.scan}</Table.Td>
                    <Table.Td>
                      {d.uploaded_at}
                      <Text size="xs" c="dimmed">
                        {d.uploader}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      {d.withdrawn ? (
                        <Text size="sm">{d.withdrawn}</Text>
                      ) : (
                        d.withdraw_url && (
                          <ReasonForm
                            url={d.withdraw_url}
                            label={t("protocol_documents.withdraw_submit")}
                            placeholder={t("protocol_documents.withdraw_reason")}
                            minLength={5}
                            color="red"
                          />
                        )
                      )}
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
        )}
      </Card>
      {upload && (
        <Card withBorder padding="lg" maw={960}>
          <UploadForm url={upload.url} kinds={upload.kinds} />
        </Card>
      )}
    </Stack>
  )
}
