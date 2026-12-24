// ビューアーの「チェック」（DS-03 決定 7）: エディットチェックの表（対象・前提条件・満たすべき条件・クエリ文）。
// 画面編集ができるときは行に「編集」（有効/無効とメッセージ）を出す。
// 上の帯でしぼり込む（2026-12-13 のユーザーの選択）: 文字（OID・名前・種類・対象・式（元の式と読める形）・クエリ文・出典）、
// フォーム（対象と式が参照するフォーム）、種類、状態（有効・無効・AI 生成・逸脱の対象）
import { Badge, Card, Code, Group, Select, Stack, Table, Text } from "@mantine/core"
import { useMemo, useState } from "react"
import EditButton from "@/components/spec/EditButton"
import Expr from "@/components/spec/Expr"
import SpecFilterBar, { formChoices, matchText, type FormOption } from "@/components/spec/SpecFilterBar"
import { useT } from "@/lib/i18n"
import type { SpecCheck } from "@/types/spec_view"

type State = "active" | "inactive" | "ai" | "deviation"
const STATE_TEST: Record<State, (c: SpecCheck) => boolean> = {
  active: (c) => c.active,
  inactive: (c) => !c.active,
  ai: (c) => c.origin === "ai",
  deviation: (c) => c.deviation,
}

export default function SpecChecks({ checks, forms }: { checks: SpecCheck[]; forms: FormOption[] }) {
  const t = useT()
  const [query, setQuery] = useState("")
  const [form, setForm] = useState<string | null>(null)
  const [category, setCategory] = useState<string | null>(null)
  const [state, setState] = useState<State | null>(null)
  const formData = useMemo(() => formChoices(forms, new Set(checks.flatMap((c) => c.forms))), [forms, checks])
  const categories = useMemo(() => [...new Set(checks.map((c) => c.category))], [checks])
  if (checks.length === 0) return <Text c="dimmed">{t("study_build.viewer.none")}</Text>
  const shown = checks.filter(
    (c) =>
      (form === null || c.forms.includes(form)) &&
      (category === null || c.category === category) &&
      (state === null || STATE_TEST[state](c)) &&
      matchText(
        [
          c.oid,
          c.name,
          c.category,
          c.target.raw,
          c.target.text,
          c.condition?.raw,
          c.condition?.text,
          c.assert?.raw,
          c.assert?.text,
          c.message,
          c.source,
        ],
        query,
      ),
  )
  return (
    <Stack gap="md">
      <SpecFilterBar testId="spec-checks-filter" query={query} onQuery={setQuery} shown={shown.length} total={checks.length}>
        <Select
          size="xs"
          w={220}
          data={formData}
          value={form}
          onChange={setForm}
          placeholder={t("study_build.viewer.filter.all_forms")}
          aria-label={t("study_build.viewer.filter.form")}
          clearable
          searchable
          data-testid="spec-checks-filter-form"
        />
        <Select
          size="xs"
          w={170}
          data={categories}
          value={category}
          onChange={setCategory}
          placeholder={t("study_build.viewer.filter.all_categories")}
          aria-label={t("study_build.viewer.filter.category")}
          clearable
          data-testid="spec-checks-filter-category"
        />
        <Select
          size="xs"
          w={170}
          data={(Object.keys(STATE_TEST) as State[]).map((s) => ({ value: s, label: t(`study_build.viewer.filter.states.${s}`) }))}
          value={state}
          onChange={(v) => setState(v as State | null)}
          placeholder={t("study_build.viewer.filter.all_states")}
          aria-label={t("study_build.viewer.filter.state")}
          clearable
          data-testid="spec-checks-filter-state"
        />
      </SpecFilterBar>
      {shown.length === 0 ? (
        <Text c="dimmed" size="sm" data-testid="spec-checks-filter-none">
          {t("study_build.viewer.filter.none")}
        </Text>
      ) : (
        <CheckTable checks={shown} />
      )}
    </Stack>
  )
}

function CheckTable({ checks }: { checks: SpecCheck[] }) {
  const t = useT()
  return (
    <Card withBorder padding="lg">
      <Table.ScrollContainer minWidth={1000}>
        <Table verticalSpacing={8} data-testid="spec-checks">
          <Table.Thead>
            <Table.Tr>
              <Table.Th w={240}>{t("study_build.viewer.check")}</Table.Th>
              <Table.Th w={200}>{t("study_build.viewer.target")}</Table.Th>
              <Table.Th>{t("study_build.viewer.assert")}</Table.Th>
              <Table.Th w={280}>{t("study_build.viewer.message")}</Table.Th>
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {checks.map((c) => (
              <Table.Tr key={c.oid} opacity={c.active ? 1 : 0.55} data-testid={`spec-check-${c.oid}`}>
                <Table.Td>
                  <Group gap={4} justify="space-between" wrap="nowrap" align="flex-start">
                    <Text size="sm" fw={600}>
                      {c.name}
                    </Text>
                    <EditButton elementKey={`check:${c.oid}`} name={c.name} />
                  </Group>
                  <Code fz="xs">{c.oid}</Code>
                  <Group gap={4} mt={2}>
                    <Badge size="xs" variant="light" color="gray">
                      {c.category}
                    </Badge>
                    {!c.active && (
                      <Badge size="xs" variant="light" color="red">
                        {t("study_build.viewer.inactive")}
                      </Badge>
                    )}
                    {c.deviation && (
                      <Badge size="xs" variant="light" color="grape">
                        {t("study_build.viewer.deviation")}
                      </Badge>
                    )}
                    {c.origin === "ai" && (
                      <Badge size="xs" variant="light" color="orange">
                        {t("study_build.viewer.origin_ai")}
                      </Badge>
                    )}
                  </Group>
                  <Text size="xs" c="dimmed">
                    {[c.run_on, t("study_build.viewer.tests", { count: c.tests }), c.source].filter(Boolean).join("　")}
                  </Text>
                </Table.Td>
                <Table.Td>
                  <Expr value={c.target} />
                </Table.Td>
                <Table.Td>
                  <Stack gap={6}>
                    <Expr value={c.condition} label={t("study_build.viewer.condition")} />
                    <Expr value={c.assert} />
                  </Stack>
                </Table.Td>
                <Table.Td>
                  <Text size="sm">{c.message}</Text>
                </Table.Td>
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      </Table.ScrollContainer>
    </Card>
  )
}
