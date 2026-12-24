// ログ形式（繰り返しグループ）の行の一覧（DS-05 13 章。2026-12-13 のユーザーの選択）: グループの上の帯で行をしぼり
// （すべて・クエリのある行・誤りや警告のある行・未入力の必須項目のある行、文字で探す）、行をたためる（たたんだ行は spec の
// summary_items の値と印の 1 行）。未入力は誤り・警告と別の印（2026-12-13 のユーザーの選択）。
// 保存していない入力のある行は、しぼっても隠さない。入力画面とプレビューで使う。
// 行ごとに入力完了にするフォーム（log の Visit のフォーム。DS-05 決定 12）は、行の状態のバッジと「入力中の行」のしぼり込みを出す
import { Badge, Button, Group, Paper, SegmentedControl, Stack, Text, TextInput, UnstyledButton } from "@mantine/core"
import { IconChevronDown, IconChevronRight, IconSearch } from "@tabler/icons-react"
import { useEffect, useMemo, useRef, useState, type ReactNode } from "react"
import { useT } from "@/lib/i18n"
import { toList } from "@/lib/formModel"
import type { GroupDef, ItemDef } from "@/types/data_capture"

export type LogRow = {
  id: string
  title: string
  summary: string[]
  queries: number // 終わっていないクエリ（未回答・回答済み）の数
  problems: number // 入力の誤り・表示条件や式の警告・チェックに合わない値・表示条件に当たらない値の数
  missing: number // 未入力の必須項目（表示中で自動計算でないもの）の数
  unsaved: boolean // 保存していない入力がある（しぼり込みで隠れたら数を帯に出す）
  removed: boolean
  search: string // 文字で探すときに見る文（小文字）
  status?: "in_progress" | "complete" | null // 行ごとに入力完了にするフォームの保存済みの行の状態
  actions?: ReactNode
  notices?: ReactNode
  body: ReactNode
}

type Filter = "all" | "in_progress" | "queries" | "problems" | "missing"

// たたんだ行の要約に出す項目: spec の summary_items、なければ使用終了でない初めの 3 項目
export function summaryItems(group: GroupDef): ItemDef[] {
  if (group.summary_items?.length) return group.summary_items.flatMap((oid) => group.items.filter((i) => i.oid === oid))
  return group.items.filter((i) => !i.retired).slice(0, 3)
}

// 値の読める形（選択肢はラベル、未実施は「未実施」、空は「—」）。複数の値は sep（言語ファイルの common.comma）で区切る
export function displayValue(
  item: ItemDef,
  value: string | string[] | null | undefined,
  notDone: boolean,
  notDoneText: string,
  sep: string,
): string {
  if (notDone) return notDoneText
  const codes = toList(value)
  if (codes.length === 0) return "—"
  if (!item.choices) return codes.join(sep)
  return codes.map((c) => item.choices!.find((x) => x.code === c)?.label ?? c).join(sep)
}

export function LogRows(props: {
  group: string
  rows: LogRow[]
  withQueries: boolean
  initiallyOpen: (row: LogRow) => boolean
  forceOpen?: string[] // 開いて見せる行（保存できなかった行・クエリの一覧から来た行）
  testIdPrefix?: string // プレビューは "preview-"
}) {
  const { group, rows, withQueries } = props
  const prefix = props.testIdPrefix ?? ""
  const t = useT()
  const [filter, setFilter] = useState<Filter>("all")
  const [query, setQuery] = useState("")
  const [open, setOpen] = useState<Set<string>>(
    () => new Set([...rows.filter(props.initiallyOpen).map((r) => r.id), ...(props.forceOpen ?? [])]),
  )
  const seen = useRef(new Set(rows.map((r) => r.id)))

  // 新しく足した行は、初めの決まりで開く。画面で足した行（保存していない行）が来たら、見えるようにしぼり込みを外す
  useEffect(() => {
    const added = rows.filter((r) => !seen.current.has(r.id))
    if (added.length === 0) return
    for (const r of added) seen.current.add(r.id)
    const toOpen = added.filter(props.initiallyOpen).map((r) => r.id)
    if (toOpen.length > 0) setOpen((prev) => new Set([...prev, ...toOpen]))
    if (added.some((r) => r.unsaved)) {
      setFilter("all")
      setQuery("")
    }
  }, [rows, props.initiallyOpen])

  const force = (props.forceOpen ?? []).join("\u0000")
  useEffect(() => {
    if (force === "") return
    setOpen((prev) => new Set([...prev, ...force.split("\u0000")]))
  }, [force])

  const counts = useMemo(
    () => ({
      queries: rows.filter((r) => r.queries > 0).length,
      problems: rows.filter((r) => r.problems > 0).length,
      missing: rows.filter((r) => r.missing > 0).length,
      inProgress: rows.filter((r) => r.status === "in_progress").length,
    }),
    [rows],
  )
  const needle = query.trim().toLowerCase()
  // 保存していない入力のある行も、条件に合わなければ隠す（隠した数は帯に出す。2026-12-15 のユーザーの選択で DS-05 決定 8 を改めた）
  const shown = rows.filter((r) => {
    if (filter === "in_progress" && r.status !== "in_progress") return false
    if (filter === "queries" && r.queries === 0) return false
    if (filter === "problems" && r.problems === 0) return false
    if (filter === "missing" && r.missing === 0) return false
    return needle === "" || r.search.includes(needle)
  })
  const filtered = filter !== "all" || needle !== ""
  const hiddenUnsaved = filtered ? rows.filter((r) => r.unsaved && !shown.includes(r)).length : 0
  const toggle = (id: string) =>
    setOpen((prev) => {
      const next = new Set(prev)
      if (next.has(id)) next.delete(id)
      else next.add(id)
      return next
    })

  if (rows.length === 0) return null
  const rowLevel = rows.some((r) => r.status)
  const options = [
    { value: "all", label: t("form.rows.all", { n: rows.length }) },
    ...(rowLevel ? [{ value: "in_progress", label: t("form.rows.in_progress", { n: counts.inProgress }) }] : []),
    ...(withQueries ? [{ value: "queries", label: t("form.rows.queries", { n: counts.queries }) }] : []),
    { value: "problems", label: t("form.rows.problems", { n: counts.problems }) },
    { value: "missing", label: t("form.rows.missing", { n: counts.missing }) },
  ]

  return (
    <Stack gap="xs">
      <Group gap="sm" wrap="wrap" data-testid={`${prefix}rows-bar-${group}`}>
        <SegmentedControl
          size="xs"
          value={filter}
          onChange={(v) => setFilter(v as Filter)}
          data={options}
          data-testid={`${prefix}rows-filter-${group}`}
        />
        <TextInput
          size="xs"
          w={220}
          leftSection={<IconSearch size={14} />}
          placeholder={t("form.rows.search")}
          aria-label={t("form.rows.search")}
          value={query}
          onChange={(e) => setQuery(e.currentTarget.value)}
          data-testid={`${prefix}rows-search-${group}`}
        />
        <Group gap={4} ml="auto">
          {filtered && (
            <Text size="xs" c="dimmed" data-testid={`${prefix}rows-count-${group}`}>
              {t("form.rows.count", { shown: shown.length, n: rows.length })}
            </Text>
          )}
          <Button
            size="compact-xs"
            variant="subtle"
            onClick={() => setOpen(new Set(rows.map((r) => r.id)))}
            data-testid={`${prefix}rows-expand-${group}`}
          >
            {t("form.rows.expand_all")}
          </Button>
          <Button size="compact-xs" variant="subtle" onClick={() => setOpen(new Set())} data-testid={`${prefix}rows-collapse-${group}`}>
            {t("form.rows.collapse_all")}
          </Button>
        </Group>
      </Group>
      {hiddenUnsaved > 0 && (
        <Text c="orange.8" size="sm" data-testid={`${prefix}rows-hidden-unsaved-${group}`}>
          {t("form.rows.hidden_unsaved", { n: hiddenUnsaved })}
        </Text>
      )}
      {shown.length === 0 && (
        <Text c="dimmed" size="sm" data-testid={`${prefix}rows-none-${group}`}>
          {t("form.rows.none")}
        </Text>
      )}
      {shown.map((row) => {
        const isOpen = open.has(row.id)
        return (
          <Paper
            key={row.id}
            withBorder
            p="sm"
            radius="sm"
            bg={row.removed ? "gray.0" : undefined}
            data-testid={`${prefix}row-${group}-${row.id}`}
          >
            <Group justify="space-between" wrap="nowrap" gap="xs">
              <UnstyledButton
                onClick={() => toggle(row.id)}
                aria-expanded={isOpen}
                style={{ flex: "1 1 auto", minWidth: 0 }}
                data-testid={`${prefix}row-toggle-${group}-${row.id}`}
              >
                <Group gap={6} wrap="nowrap">
                  {isOpen ? <IconChevronDown size={16} /> : <IconChevronRight size={16} />}
                  <Text fw={600} size="sm" style={{ whiteSpace: "nowrap" }}>
                    {row.title}
                  </Text>
                  {row.summary.length > 0 && (
                    <Text size="sm" c="dimmed" truncate data-testid={`${prefix}row-summary-${group}-${row.id}`}>
                      {row.summary.join(t("form.rows.summary_sep"))}
                    </Text>
                  )}
                </Group>
              </UnstyledButton>
              <Group gap={6} wrap="nowrap">
                {row.status && (
                  <Badge
                    size="sm"
                    color={row.status === "complete" ? "teal" : "yellow"}
                    variant="light"
                    data-testid={`${prefix}row-status-${group}-${row.id}`}
                  >
                    {t(row.status === "complete" ? "form.rows.badge_complete" : "form.rows.badge_in_progress")}
                  </Badge>
                )}
                {row.queries > 0 && (
                  <Badge size="sm" color="orange" variant="light" data-testid={`${prefix}row-queries-${group}-${row.id}`}>
                    {t("form.rows.badge_queries", { n: row.queries })}
                  </Badge>
                )}
                {row.problems > 0 && (
                  <Badge size="sm" color="red" variant="light" data-testid={`${prefix}row-problems-${group}-${row.id}`}>
                    {t("form.rows.badge_problems", { n: row.problems })}
                  </Badge>
                )}
                {/* 未入力は薄い黄の塗り（light の黄は字が薄いので、地を yellow.2・字を濃くする） */}
                {row.missing > 0 && (
                  <Badge size="sm" color="yellow.2" c="dark.6" variant="filled" data-testid={`${prefix}row-missing-${group}-${row.id}`}>
                    {t("form.rows.badge_missing", { n: row.missing })}
                  </Badge>
                )}
                {row.unsaved && (
                  <Badge size="sm" color="blue" variant="light">
                    {t("form.rows.badge_unsaved")}
                  </Badge>
                )}
                {row.removed && (
                  <Badge size="sm" color="gray" variant="light">
                    {t("form.rows.badge_removed")}
                  </Badge>
                )}
                {row.actions}
              </Group>
            </Group>
            {isOpen && (
              <Stack gap="xs" mt="xs">
                {row.notices}
                {row.body}
              </Stack>
            )}
          </Paper>
        )
      })}
    </Stack>
  )
}
