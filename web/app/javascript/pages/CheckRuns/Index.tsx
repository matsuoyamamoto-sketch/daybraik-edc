// エディットチェックの実行状況（DS-06 9 章）: 手動の全例バッチ（check.run）、実行の記録、チェックごとの集計（query.read）
import { useForm } from "@inertiajs/react"
import { Badge, Button, Card, MultiSelect, SimpleGrid, Stack, Table, Text, TextInput, Title } from "@mantine/core"
import type { FormEvent } from "react"
import EmptyState from "@/components/EmptyState"
import PageHeader from "@/components/PageHeader"
import PostButton from "@/components/PostButton"
import { useT } from "@/lib/i18n"

type Option = { value: string; label: string }
type Run = {
  id: number
  kind: string
  kind_code: string
  status: string
  status_code: string
  error: string | null
  scope: string
  version: string
  requested_at: string
  requester: string
  duration: string
  counts: string
  mismatches: string | null
}
type Summary = { check: string; fails: number; open_queries: number; data_correct: number }
type Props = {
  study: { id: number; oid: string }
  runs: Run[]
  request: { url: string; checks: Option[] } | null
  trial: { url: string; subjects: number } | null
  summary: Summary[] | null
}

const STATUS_COLORS: Record<string, string> = { queued: "gray", running: "blue", done: "teal", failed: "red" }

function RequestForm({ url, checks }: { url: string; checks: Option[] }) {
  const t = useT()
  const form = useForm({ sites: "", subjects: "", checks: [] as string[] })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(url, { preserveState: true, preserveScroll: true, onSuccess: () => form.reset() })
  }
  return (
    <form onSubmit={submit}>
      <Stack gap="sm">
        <Title order={3} size="h4">
          {t("checks.runs.request_title")}
        </Title>
        <Text size="sm" c="dimmed">
          {t("checks.runs.request_hint")}
        </Text>
        <SimpleGrid cols={{ base: 1, sm: 2 }}>
          <TextInput
            label={t("checks.runs.sites")}
            placeholder="11, 12"
            value={form.data.sites}
            onChange={(e) => form.setData("sites", e.currentTarget.value)}
          />
          <TextInput
            label={t("checks.runs.subjects")}
            placeholder="11-001"
            value={form.data.subjects}
            onChange={(e) => form.setData("subjects", e.currentTarget.value)}
          />
        </SimpleGrid>
        <MultiSelect
          label={t("checks.runs.checks")}
          data={checks}
          searchable
          clearable
          value={form.data.checks}
          onChange={(v) => form.setData("checks", v)}
        />
        <div>
          <Button type="submit" loading={form.processing} data-testid="check-run-submit">
            {t("checks.runs.request_submit")}
          </Button>
        </div>
      </Stack>
    </form>
  )
}

export default function CheckRunsIndex({ study, runs, request, trial, summary }: Props) {
  const t = useT()
  return (
    <Stack gap="lg">
      <PageHeader title={t("checks.runs.title", { oid: study.oid })} description={t("checks.runs.intro")} />
      {trial && (
        <Card withBorder padding="lg" maw={960} data-testid="check-trial">
          <Stack gap="sm">
            <Title order={3} size="h4">
              {t("checks.trial.title")}
            </Title>
            <Text size="sm" c="dimmed">
              {t("checks.trial.hint")}
            </Text>
            <Text size="sm" c={trial.subjects === 0 ? "orange.8" : undefined} data-testid="check-trial-subjects">
              {trial.subjects === 0 ? t("checks.trial.no_subjects") : t("checks.trial.subjects", { n: trial.subjects })}
            </Text>
            <div>
              <PostButton url={trial.url} data-testid="check-trial-submit">
                {t("checks.trial.submit")}
              </PostButton>
            </div>
          </Stack>
        </Card>
      )}
      {request && (
        <Card withBorder padding="lg" maw={960}>
          <RequestForm url={request.url} checks={request.checks} />
        </Card>
      )}
      <Card withBorder padding="lg">
        <Stack gap="sm">
          <Title order={3} size="h4">
            {t("checks.runs.list_title")}
          </Title>
          {runs.length === 0 ? (
            <EmptyState testId="check-runs-none">{t("checks.runs.none")}</EmptyState>
          ) : (
            <Table.ScrollContainer minWidth={1100}>
              <Table verticalSpacing="sm" data-testid="check-runs">
                <Table.Thead>
                  <Table.Tr>
                    <Table.Th w={60}>ID</Table.Th>
                    <Table.Th w={110}>{t("checks.runs.kind")}</Table.Th>
                    <Table.Th w={120}>{t("checks.runs.status")}</Table.Th>
                    <Table.Th>{t("checks.runs.scope")}</Table.Th>
                    <Table.Th w={70}>{t("checks.runs.version")}</Table.Th>
                    <Table.Th w={190}>{t("checks.runs.requested")}</Table.Th>
                    <Table.Th w={90}>{t("checks.runs.duration")}</Table.Th>
                    <Table.Th>{t("checks.runs.counts")}</Table.Th>
                  </Table.Tr>
                </Table.Thead>
                <Table.Tbody>
                  {runs.map((r) => (
                    <Table.Tr key={r.id}>
                      <Table.Td>{r.id}</Table.Td>
                      <Table.Td>{r.kind}</Table.Td>
                      <Table.Td>
                        <Badge variant="light" color={STATUS_COLORS[r.status_code] ?? "gray"}>
                          {r.status}
                        </Badge>
                        {r.error && (
                          <Text size="xs" c="red.8" mt={4}>
                            {r.error}
                          </Text>
                        )}
                      </Table.Td>
                      <Table.Td>
                        <Text size="sm">{r.scope}</Text>
                      </Table.Td>
                      <Table.Td>{r.version}</Table.Td>
                      <Table.Td>
                        <Text size="sm">{r.requested_at}</Text>
                        <Text size="xs" c="dimmed">
                          {r.requester}
                        </Text>
                      </Table.Td>
                      <Table.Td>{r.duration}</Table.Td>
                      <Table.Td>
                        <Text size="sm">{r.counts}</Text>
                        {r.mismatches && (
                          <Text size="xs" c="orange.8">
                            {r.mismatches}
                          </Text>
                        )}
                      </Table.Td>
                    </Table.Tr>
                  ))}
                </Table.Tbody>
              </Table>
            </Table.ScrollContainer>
          )}
        </Stack>
      </Card>
      {summary && (
        <Card withBorder padding="lg" maw={960}>
          <Stack gap="sm">
            <Title order={3} size="h4">
              {t("checks.runs.summary_title")}
            </Title>
            {summary.length === 0 ? (
              <EmptyState testId="check-summary-none">{t("checks.runs.none")}</EmptyState>
            ) : (
              <Table verticalSpacing="xs" data-testid="check-summary">
                <Table.Thead>
                  <Table.Tr>
                    <Table.Th>{t("checks.runs.check")}</Table.Th>
                    <Table.Th w={120}>{t("checks.runs.fails")}</Table.Th>
                    <Table.Th w={140}>{t("checks.runs.open_queries")}</Table.Th>
                    <Table.Th w={220}>{t("checks.runs.data_correct")}</Table.Th>
                  </Table.Tr>
                </Table.Thead>
                <Table.Tbody>
                  {summary.map((s) => (
                    <Table.Tr key={s.check}>
                      <Table.Td fw={600}>{s.check}</Table.Td>
                      <Table.Td>{s.fails}</Table.Td>
                      <Table.Td>{s.open_queries}</Table.Td>
                      <Table.Td>{s.data_correct}</Table.Td>
                    </Table.Tr>
                  ))}
                </Table.Tbody>
              </Table>
            )}
          </Stack>
        </Card>
      )}
    </Stack>
  )
}
