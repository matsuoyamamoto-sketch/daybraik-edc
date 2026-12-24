// ビューアーの「コードリスト」（DS-03 決定 7）: コードリストごとに、選択肢の表と使う項目。
// SDTM の値（submission_value）の列は出さない（2026-12-13 のユーザーの決定。SDTM 周りは EDC と別のシステムで扱う）。
// 画面編集ができるときは見出しに「編集」（選択肢の表示と末尾への追加）を出す。
// 上の帯でしぼり込む（2026-12-13 のユーザーの選択）: 文字（OID・名前・使う項目・コード・表示）、使うフォーム、使用終了の選択肢を隠す
// 最後の割付の群のコードリスト（CL.ARM。auto）は randomization.arms から自動で作るため「編集」を出さず、自動の印を出す（2026-12-17）
import { Card, Checkbox, Code, Group, Select, SimpleGrid, Stack, Table, Text } from "@mantine/core"
import { useMemo, useState } from "react"
import EditButton from "@/components/spec/EditButton"
import SpecFilterBar, { formChoices, matchText, type FormOption } from "@/components/spec/SpecFilterBar"
import { useT } from "@/lib/i18n"
import type { SpecCodelist } from "@/types/spec_view"

const formOf = (itemKey: string) => itemKey.split(".")[0]

export default function SpecCodelists({ codelists, forms }: { codelists: SpecCodelist[]; forms: FormOption[] }) {
  const t = useT()
  const [query, setQuery] = useState("")
  const [form, setForm] = useState<string | null>(null)
  const [hideRetired, setHideRetired] = useState(false)
  const formData = useMemo(() => formChoices(forms, new Set(codelists.flatMap((c) => c.used_by.map(formOf)))), [forms, codelists])
  if (codelists.length === 0) return <Text c="dimmed">{t("study_build.viewer.none")}</Text>
  const shown = codelists.filter(
    (c) =>
      (form === null || c.used_by.some((k) => formOf(k) === form)) &&
      matchText([c.oid, c.name, c.data_type, c.ct, ...c.used_by, ...c.items.flatMap((i) => [i.code, i.decode])], query),
  )
  return (
    <Stack gap="md">
      <SpecFilterBar testId="spec-codelists-filter" query={query} onQuery={setQuery} shown={shown.length} total={codelists.length}>
        <Select
          size="xs"
          w={240}
          data={formData}
          value={form}
          onChange={setForm}
          placeholder={t("study_build.viewer.filter.all_forms")}
          aria-label={t("study_build.viewer.filter.form")}
          clearable
          searchable
          data-testid="spec-codelists-filter-form"
        />
        <Checkbox
          size="xs"
          label={t("study_build.viewer.filter.hide_retired")}
          checked={hideRetired}
          onChange={(e) => setHideRetired(e.currentTarget.checked)}
          data-testid="spec-codelists-filter-retired"
        />
      </SpecFilterBar>
      {shown.length === 0 && (
        <Text c="dimmed" size="sm" data-testid="spec-codelists-filter-none">
          {t("study_build.viewer.filter.none")}
        </Text>
      )}
      <CodelistCards codelists={shown} hideRetired={hideRetired} />
    </Stack>
  )
}

function CodelistCards({ codelists, hideRetired }: { codelists: SpecCodelist[]; hideRetired: boolean }) {
  const t = useT()
  return (
    <SimpleGrid cols={{ base: 1, lg: 2 }} spacing="md">
      {codelists.map((c) => (
        <Card key={c.oid} withBorder padding="md" data-testid={`spec-codelist-${c.oid}`}>
          <Stack gap={6}>
            <Group gap="xs" justify="space-between" wrap="nowrap">
              <Text fw={600}>
                <Code>{c.oid}</Code> {c.name}
              </Text>
              {!c.auto && <EditButton elementKey={`codelist:${c.oid}`} name={c.name} />}
            </Group>
            {c.auto && (
              <Text size="xs" c="blue.8" data-testid={`spec-codelist-auto-${c.oid}`}>
                {t("study_build.viewer.auto_codelist")}
              </Text>
            )}
            <Text size="xs" c="dimmed">
              {[
                c.data_type,
                c.ct && `${t("study_build.viewer.ct")} ${c.ct}`,
                c.used_by.length > 0 && `${t("study_build.viewer.used_by")}: ${c.used_by.join(", ")}`,
              ]
                .filter(Boolean)
                .join("　")}
            </Text>
            <Table verticalSpacing={2} withTableBorder>
              <Table.Thead>
                <Table.Tr>
                  <Table.Th w={110}>{t("study_build.viewer.code")}</Table.Th>
                  <Table.Th>{t("study_build.viewer.decode")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {c.items
                  .filter((i) => !(hideRetired && i.retired))
                  .map((i) => (
                  <Table.Tr key={i.code} opacity={i.retired ? 0.55 : 1}>
                    <Table.Td>
                      <Code>{i.code}</Code>
                    </Table.Td>
                    <Table.Td>
                      {i.decode}
                      {i.retired && (
                        <Text size="xs" c="red.8">
                          {t("study_build.viewer.retired")}: {i.retired}
                        </Text>
                      )}
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Stack>
        </Card>
      ))}
    </SimpleGrid>
  )
}
