// 割付表（非盲検。DS-09 7 章・12 章）: 登録した表（行数・使った行・SHA-256・理由・使用中止）、層ごとの残りの行数、
// 登録（CSV・Excel。ユーザーの決定 19）。登録の前に「確認する」でファイルを送り、DB の確かめ（群・層・水準・順番・割付番号）と
// 層ごと・群ごとの行数を見せる（保存しない）。「登録する」で同じファイルを送り直す（SHA-256 が確認のときと同じことをサーバが確かめる）
import { Alert, Badge, Button, Card, FileInput, Group, List, Stack, Table, Text, Textarea, Title } from "@mantine/core"
import { IconAlertTriangle, IconCheck, IconFileUpload, IconInfoCircle } from "@tabler/icons-react"
import dayjs from "dayjs"
import { useState } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import PageHeader from "@/components/PageHeader"
import UnblindedTabs from "@/components/randomization/UnblindedTabs"
import { useSending } from "@/hooks/useSending"
import { postForm } from "@/lib/http"
import { useT } from "@/lib/i18n"
import type { ListInfo, ListPreview, ListPreviewResponse, ListsProps } from "@/types/randomization"

const fmt = (iso: string) => dayjs(iso).format("YYYY-MM-DD HH:mm")

function RetireButton({ list }: { list: ListInfo }) {
  const t = useT()
  const [open, setOpen] = useState(false)
  const [reason, setReason] = useState("")
  const { sending: busy, post } = useSending()
  return (
    <>
      <Button size="xs" variant="subtle" color="red" onClick={() => setOpen(true)} data-testid={`retire-${list.id}`}>
        {t("randomization.lists.retire")}
      </Button>
      <ConfirmModal
        opened={open}
        onClose={() => setOpen(false)}
        title={t("randomization.lists.retire_title", { id: list.id })}
        cancelLabel={t("randomization.lists.cancel")}
        okLabel={t("randomization.lists.retire")}
        okColor="red"
        loading={busy}
        disabled={reason.trim().length < 5}
        onOk={() => post(list.retire_url, { reason }, { onSuccess: () => setOpen(false) })}
      >
        <Text size="sm">{t("randomization.lists.retire_hint")}</Text>
        <Textarea label={t("randomization.lists.retire_reason")} value={reason} onChange={(e) => setReason(e.currentTarget.value)} autosize minRows={2} />
      </ConfirmModal>
    </>
  )
}

function PreviewView({ preview }: { preview: ListPreview }) {
  const t = useT()
  return (
    <Stack gap="xs" data-testid="list-preview">
      <Text size="sm">
        {t("randomization.lists.preview_summary", { file: preview.file_name, format: preview.format, rows: preview.rows })}
      </Text>
      <Text size="xs" ff="monospace" c="dimmed">
        SHA-256 {preview.sha256}
      </Text>
      <Table withTableBorder>
        <Table.Thead>
          <Table.Tr>
            <Table.Th>{t("randomization.lists.columns.stratum")}</Table.Th>
            {preview.arms.map((a) => (
              <Table.Th key={a.code} ta="right">
                {a.code} {a.name}
              </Table.Th>
            ))}
            <Table.Th ta="right">{t("randomization.lists.columns.total")}</Table.Th>
            <Table.Th />
          </Table.Tr>
        </Table.Thead>
        <Table.Tbody>
          {preview.strata.map((s) => (
            <Table.Tr key={s.stratum}>
              <Table.Td>
                <Text size="xs" ff="monospace">
                  {s.stratum}
                </Text>
              </Table.Td>
              {preview.arms.map((a) => (
                <Table.Td key={a.code} className="edc-num" ta="right">
                  {s.counts[a.code] ?? 0}
                </Table.Td>
              ))}
              <Table.Td className="edc-num" ta="right">
                {s.rows}
              </Table.Td>
              <Table.Td>{s.rand_no && <Badge size="xs" variant="light">{t("randomization.lists.rand_no_yes")}</Badge>}</Table.Td>
            </Table.Tr>
          ))}
        </Table.Tbody>
      </Table>
    </Stack>
  )
}

function UploadCard({ urls }: { urls: ListsProps["urls"] }) {
  const t = useT()
  const [file, setFile] = useState<File | null>(null)
  const [reason, setReason] = useState("")
  const { sending: busy, setSending: setBusy, post } = useSending()
  const [preview, setPreview] = useState<ListPreview | null>(null)
  const [error, setError] = useState<{ message: string; errors: { path: string; message: string }[] } | null>(null)

  const check = async () => {
    if (!file) return
    setBusy(true)
    setPreview(null)
    setError(null)
    const form = new FormData()
    form.append("file", file)
    form.append("reason", reason)
    try {
      const res = await postForm<ListPreviewResponse>(urls.preview, form)
      if (res.ok) setPreview(res.preview)
      else setError({ message: res.message, errors: res.errors ?? [] })
    } catch {
      setError({ message: t("randomization.lists.request_failed"), errors: [] })
    } finally {
      setBusy(false)
    }
  }

  const register = () => {
    if (!file || !preview) return
    post(
      urls.create,
      { file, reason, expected_sha256: preview.sha256 },
      { forceFormData: true },
    )
  }

  return (
    <Card withBorder>
      <Title order={3} size="h4" mb="xs">
        {t("randomization.lists.upload_title")}
      </Title>
      <Stack gap="sm">
        <Text size="sm" c="dimmed">
          {t("randomization.lists.upload_hint")}
        </Text>
        <FileInput
          label={t("randomization.lists.file")}
          accept=".csv,.xlsx"
          value={file}
          onChange={(f) => {
            setFile(f)
            setPreview(null)
            setError(null)
          }}
          leftSection={<IconFileUpload size={16} />}
          clearable
          data-testid="list-file"
        />
        <Textarea
          label={t("randomization.lists.reason")}
          value={reason}
          onChange={(e) => {
            setReason(e.currentTarget.value)
            setPreview(null)
          }}
          autosize
          minRows={2}
          data-testid="list-reason"
        />
        {error && (
          <Alert color="red" variant="light" icon={<IconAlertTriangle size={18} />} data-testid="list-error">
            <Text size="sm">{error.message}</Text>
            {error.errors.length > 0 && (
              <List size="sm" mt={4}>
                {error.errors.slice(0, 50).map((e, i) => (
                  <List.Item key={i}>
                    {e.path}: {e.message}
                  </List.Item>
                ))}
              </List>
            )}
          </Alert>
        )}
        {preview && <PreviewView preview={preview} />}
        <Group justify="flex-end">
          <Button variant="light" onClick={check} loading={busy && !preview} disabled={!file || reason.trim().length < 5} data-testid="list-preview-button">
            {t("randomization.lists.preview")}
          </Button>
          <Button color="orange" leftSection={<IconCheck size={16} />} onClick={register} loading={busy && !!preview} disabled={!preview} data-testid="list-register">
            {t("randomization.lists.register")}
          </Button>
        </Group>
      </Stack>
    </Card>
  )
}

export default function RandomizationLists({ method, tabs, lists, remaining, list_method, can_upload, urls }: ListsProps) {
  const t = useT()
  return (
    <>
      <PageHeader title={t("randomization.unblinded.title")} description={t("randomization.lists.intro")} />
      <UnblindedTabs tabs={tabs} />
      {!list_method ? (
        <Alert color="gray" variant="light" icon={<IconInfoCircle size={18} />} data-testid="not-list">
          {t("randomization.lists.not_list", { method })}
        </Alert>
      ) : (
        <Stack>
          {lists.length === 0 ? (
            <Alert color="gray" variant="light" icon={<IconInfoCircle size={18} />}>
              {t("randomization.lists.empty")}
            </Alert>
          ) : (
            <Card withBorder p={0}>
              <Table data-testid="lists">
                <Table.Thead>
                  <Table.Tr>
                    {(["id", "rows", "used", "uploaded", "reason", "sha256", "status"] as const).map((c) => (
                      <Table.Th key={c}>{t(`randomization.lists.columns.${c}`)}</Table.Th>
                    ))}
                    <Table.Th />
                  </Table.Tr>
                </Table.Thead>
                <Table.Tbody>
                  {lists.map((l) => (
                    <Table.Tr key={l.id}>
                      <Table.Td className="edc-num">{l.id}</Table.Td>
                      <Table.Td className="edc-num">{l.rows}</Table.Td>
                      <Table.Td className="edc-num">{l.used}</Table.Td>
                      <Table.Td>
                        <Text size="sm">{fmt(l.uploaded_at)}</Text>
                        <Text size="xs" c="dimmed">
                          {l.uploaded_by}
                        </Text>
                      </Table.Td>
                      <Table.Td>
                        <Text size="sm">{l.reason}</Text>
                      </Table.Td>
                      <Table.Td>
                        <Text size="xs" ff="monospace">
                          {l.sha256.slice(0, 12)}…
                        </Text>
                      </Table.Td>
                      <Table.Td>
                        {l.retired_at ? (
                          <Text size="xs" c="dimmed">
                            {t("randomization.lists.retired_label", { at: fmt(l.retired_at), by: l.retired_by, reason: l.retire_reason })}
                          </Text>
                        ) : (
                          <Badge variant="light" color="teal">
                            {t("randomization.lists.active")}
                          </Badge>
                        )}
                      </Table.Td>
                      <Table.Td>
                        {can_upload && !l.retired_at && l.used === 0 && (
                          <RetireButton list={l} />
                        )}
                      </Table.Td>
                    </Table.Tr>
                  ))}
                </Table.Tbody>
              </Table>
            </Card>
          )}
          {remaining.length > 0 && (
            <Card withBorder>
              <Title order={3} size="h4" mb="xs">
                {t("randomization.lists.remaining")}
              </Title>
              <Table data-testid="remaining">
                <Table.Thead>
                  <Table.Tr>
                    <Table.Th>{t("randomization.lists.columns.stratum")}</Table.Th>
                    <Table.Th ta="right">{t("randomization.lists.columns.total")}</Table.Th>
                    <Table.Th ta="right">{t("randomization.lists.columns.remaining")}</Table.Th>
                  </Table.Tr>
                </Table.Thead>
                <Table.Tbody>
                  {remaining.map((r) => (
                    <Table.Tr key={r.stratum}>
                      <Table.Td>
                        <Text size="xs" ff="monospace">
                          {r.stratum}
                        </Text>
                      </Table.Td>
                      <Table.Td className="edc-num" ta="right">
                        {r.total}
                      </Table.Td>
                      <Table.Td className="edc-num" ta="right">
                        <Text c={r.remaining === 0 ? "red" : undefined} size="sm">
                          {r.remaining}
                        </Text>
                      </Table.Td>
                    </Table.Tr>
                  ))}
                </Table.Tbody>
              </Table>
            </Card>
          )}
          {can_upload && <UploadCard urls={urls} />}
        </Stack>
      )}
    </>
  )
}
