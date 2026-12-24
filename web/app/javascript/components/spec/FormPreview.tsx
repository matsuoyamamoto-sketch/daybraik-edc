// フォームのプレビュー（DS-03 11 章、URS-REL-003。2026-12-13 のユーザーの選択）: ビューアーの「フォーム」タブの「プレビュー」で開く窓。
// 入力画面と同じ部品（ItemField）で描き、入れた値は保存しない。表示条件・自動計算・入力の誤りは入力のたびにサーバで評価し、
// 「チェックを試す」でそのフォームを対象にするエディットチェックの判定を出す。ほかのフォーム・Visit・システムの値は空として評価する
import { Alert, Badge, Button, Code, Group, Loader, Modal, Paper, Stack, Table, Text } from "@mantine/core"
import { IconPlus, IconTrash } from "@tabler/icons-react"
import { useEffect, useMemo, useState } from "react"
import { ItemField } from "@/components/form/ItemField"
import { displayValue, LogRows, summaryItems, type LogRow } from "@/components/form/LogRows"
import { cellKey, hasContent, type CellDraft, type Drafts } from "@/lib/formModel"
import { postJson } from "@/lib/http"
import { useT } from "@/lib/i18n"
import type { CheckWarning, FormDef, GroupDef, LogicResult } from "@/types/data_capture"

const EVALUATE_DELAY_MS = 350
const openAll = () => true

type PreviewCheck = {
  oid: string
  cell: string
  outcome: "pass" | "fail" | "skip" | "void"
  message: string | null
  external: string[]
  error: string | null
}
export type PreviewLogic = LogicResult & { input_errors: Record<string, string>; checks?: PreviewCheck[] }
type Loaded = { form: FormDef; logic: PreviewLogic; checks: number }
type Rows = Record<string, string[]> // グループ → 行の名前（画面の順）

const OUTCOME_COLORS: Record<PreviewCheck["outcome"], string> = { pass: "teal", fail: "yellow", skip: "gray", void: "gray" }

function initialRows(form: FormDef): Rows {
  return Object.fromEntries(form.groups.map((g) => [g.oid, g.repeating ? [] : ["1"]]))
}

// サーバに送る行（入力した値すべて。自動計算の項目は送らない）
export function previewPayload(form: FormDef, rows: Rows, drafts: Drafts) {
  const out: Record<string, { key: string; values: Record<string, { value: string | string[] | null; not_done: boolean }> }[]> = {}
  for (const g of form.groups) {
    out[g.oid] = (rows[g.oid] ?? []).map((id) => {
      const values: Record<string, { value: string | string[] | null; not_done: boolean }> = {}
      for (const item of g.items) {
        const draft = drafts[cellKey(g.oid, id, item.oid)]
        if (!item.derivation && draft) values[item.oid] = { value: draft.notDone ? null : draft.value, not_done: draft.notDone }
      }
      return { key: id, values }
    })
  }
  return out
}

function PreviewBody({ url, loaded }: { url: string; loaded: Loaded }) {
  const t = useT()
  const { form } = loaded
  const [rows, setRows] = useState<Rows>(() => initialRows(form))
  const [drafts, setDrafts] = useState<Drafts>({})
  const [logic, setLogic] = useState<PreviewLogic>(loaded.logic)
  const [checks, setChecks] = useState<{ payload: string; results: PreviewCheck[] } | null>(null)
  const [checking, setChecking] = useState(false)
  const [failed, setFailed] = useState(false)
  const [nextId, setNextId] = useState(1)

  const payload = useMemo(() => JSON.stringify(previewPayload(form, rows, drafts)), [form, rows, drafts])
  const hidden = useMemo(() => new Set(logic.hidden), [logic])
  const [evaluated, setEvaluated] = useState(payload)
  useEffect(() => {
    if (payload === evaluated) return
    const controller = new AbortController()
    const timer = window.setTimeout(() => {
      postJson<PreviewLogic>(url, { rows: JSON.parse(payload) as unknown, checks: false }, { signal: controller.signal })
        .then((result) => {
          setLogic(result)
          setEvaluated(payload)
          setFailed(false)
        })
        .catch((e: unknown) => {
          if (!(e instanceof DOMException && e.name === "AbortError")) setFailed(true)
        })
    }, EVALUATE_DELAY_MS)
    return () => {
      window.clearTimeout(timer)
      controller.abort()
    }
  }, [payload, evaluated, url])

  const runChecks = () => {
    setChecking(true)
    postJson<PreviewLogic>(url, { rows: JSON.parse(payload) as unknown, checks: true })
      .then((result) => {
        setLogic(result)
        setEvaluated(payload)
        setChecks({ payload, results: result.checks ?? [] })
        setFailed(false)
      })
      .catch(() => setFailed(true))
      .finally(() => setChecking(false))
  }

  // 判定が「クエリになる」のチェックを、対象の項目の下に出す（入力画面の警告と同じ形）
  const warnings = useMemo(() => {
    const byKey: Record<string, CheckWarning[]> = {}
    for (const c of checks?.results ?? []) {
      if (c.outcome === "fail") (byKey[c.cell] ??= []).push({ key: c.cell, check: c.oid, message: c.message ?? c.oid, query: null })
    }
    return byKey
  }, [checks])

  const change = (key: string, next: Partial<CellDraft>) =>
    setDrafts((prev) => ({ ...prev, [key]: { ...(prev[key] ?? { value: null, notDone: false, reason: "" }), ...next } }))
  const addRow = (group: string) => {
    setRows((prev) => ({ ...prev, [group]: [...(prev[group] ?? []), `n${nextId}`] }))
    setNextId((n) => n + 1)
  }
  const removeRow = (group: string, id: string) => setRows((prev) => ({ ...prev, [group]: (prev[group] ?? []).filter((r) => r !== id) }))
  const clear = () => {
    setRows(initialRows(form))
    setDrafts({})
    setChecks(null)
  }

  const rowLabel = (group: GroupDef, id: string) => t("study_build.preview.row", { n: (rows[group.oid] ?? []).indexOf(id) + 1 })
  const renderFields = (group: GroupDef, id: string) => {
    const fields = group.items.map((item) => {
      if (item.retired) return null
      const key = cellKey(group.oid, id, item.oid)
      const draft = drafts[key]
      const cell = { value: draft?.notDone ? null : (draft?.value ?? null), notDone: draft?.notDone ?? false }
      const isHidden = hidden.has(key)
      const hiddenWithValue = isHidden && !item.derivation && hasContent(cell)
      if (isHidden && !hiddenWithValue) return null
      return (
        <ItemField
          key={key}
          item={item}
          value={cell.value}
          notDone={cell.notDone}
          draft={draft}
          stored={undefined}
          reasonRequired={false}
          derivedValue={item.derivation ? (logic.derived[key] ?? null) : undefined}
          hiddenWithValue={hiddenWithValue}
          error={logic.input_errors[key]}
          logicError={logic.errors[key]}
          checkWarnings={warnings[key]}
          readOnly={false}
          testId={`preview-${key}`}
          onChange={(next) => change(key, next)}
        />
      )
    })
    // 項目はいつも縦に並べる（spec の layout: table も横に並べない。2026-12-13 のユーザーの選択。CRF 見本の描画は layout のまま）
    return <Stack gap="md">{fields}</Stack>
  }

  // ログ形式の行は入力画面と同じ一覧（LogRows）で出す。たたむと spec の summary_items の要約を確かめられる
  const notDoneText = t("form.not_done")
  const listSep = t("common.comma")
  const logRow = (group: GroupDef, id: string): LogRow => {
    const texts: Record<string, string> = {}
    let problems = 0
    let missing = 0
    for (const item of group.items) {
      if (item.retired) continue
      const key = cellKey(group.oid, id, item.oid)
      const draft = drafts[key]
      const cell = { value: draft?.notDone ? null : (draft?.value ?? null), notDone: draft?.notDone ?? false }
      const isHidden = hidden.has(key)
      const value = item.derivation ? (logic.derived[key] ?? null) : cell.value
      texts[item.oid] = isHidden && !hasContent(cell) ? "—" : displayValue(item, value, !item.derivation && cell.notDone, notDoneText, listSep)
      problems += (logic.input_errors[key] ? 1 : 0) + (logic.errors[key] ? 1 : 0) + (warnings[key]?.length ?? 0)
      if (isHidden && !item.derivation && hasContent(cell)) problems += 1
      if (item.required && !isHidden && !item.derivation && !hasContent(cell)) missing += 1
    }
    const title = rowLabel(group, id)
    return {
      id,
      title,
      summary: summaryItems(group).map((i) => texts[i.oid] ?? "—"),
      queries: 0,
      problems,
      missing,
      unsaved: false,
      removed: false,
      search: [title, ...Object.values(texts).filter((x) => x !== "—")].join(" ").toLowerCase(),
      actions: (
        <Button
          size="compact-xs"
          variant="subtle"
          color="red"
          leftSection={<IconTrash size={14} />}
          onClick={() => removeRow(group.oid, id)}
        >
          {t("study_build.preview.remove_row")}
        </Button>
      ),
      body: renderFields(group, id),
    }
  }

  const stale = checks !== null && checks.payload !== payload
  return (
    <Stack gap="md">
      <Alert color="blue" variant="light" py={6}>
        {t("study_build.preview.note")}
      </Alert>
      {form.instructions && (
        <Text size="sm" style={{ whiteSpace: "pre-wrap" }}>
          {form.instructions}
        </Text>
      )}
      {failed && (
        <Alert color="red" variant="light" py={6}>
          {t("study_build.preview.eval_failed")}
        </Alert>
      )}
      {form.groups.map((g) => (
        <Stack key={g.oid} gap="xs" data-testid={`preview-group-${g.oid}`}>
          {g.label && <Text fw={600}>{g.label}</Text>}
          {g.repeating ? (
            <LogRows
              group={g.oid}
              rows={(rows[g.oid] ?? []).map((id) => logRow(g, id))}
              withQueries={false}
              initiallyOpen={openAll}
              testIdPrefix="preview-"
            />
          ) : (
            (rows[g.oid] ?? []).map((id) => <div key={id}>{renderFields(g, id)}</div>)
          )}
          {g.repeating && (
            <div>
              <Button
                size="xs"
                variant="default"
                leftSection={<IconPlus size={14} />}
                onClick={() => addRow(g.oid)}
                data-testid={`preview-add-${g.oid}`}
              >
                {t("study_build.preview.add_row")}
              </Button>
            </div>
          )}
        </Stack>
      ))}
      <Paper withBorder p="sm" data-testid="preview-checks">
        <Group justify="space-between" mb="xs">
          <Text fw={600}>{t("study_build.preview.checks_title")}</Text>
          <Group gap="xs">
            <Button size="xs" variant="default" onClick={clear} data-testid="preview-clear">
              {t("study_build.preview.clear")}
            </Button>
            <Button size="xs" onClick={runChecks} loading={checking} disabled={loaded.checks === 0} data-testid="preview-run-checks">
              {t("study_build.preview.run_checks", { count: loaded.checks })}
            </Button>
          </Group>
        </Group>
        {loaded.checks === 0 && (
          <Text size="sm" c="dimmed">
            {t("study_build.preview.no_checks")}
          </Text>
        )}
        {stale && (
          <Text size="sm" c="orange.8" mb="xs" data-testid="preview-checks-stale">
            {t("study_build.preview.stale")}
          </Text>
        )}
        {checks && checks.results.length > 0 && (
          <Table verticalSpacing={4} data-testid="preview-check-results">
            <Table.Thead>
              <Table.Tr>
                <Table.Th w={130}>{t("study_build.preview.check")}</Table.Th>
                <Table.Th w={120}>{t("study_build.preview.outcome")}</Table.Th>
                <Table.Th>{t("study_build.preview.message")}</Table.Th>
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {checks.results.map((c) => {
                const [group, id] = c.cell.split(".")
                const g = form.groups.find((x) => x.oid === group)
                return (
                  <Table.Tr key={`${c.oid}-${c.cell}`} data-testid={`preview-check-${c.oid}-${id}`}>
                    <Table.Td>
                      <Code fz="xs">{c.oid}</Code>
                      {g?.repeating && (
                        <Text size="xs" c="dimmed">
                          {rowLabel(g, id)}
                        </Text>
                      )}
                    </Table.Td>
                    <Table.Td>
                      <Badge color={OUTCOME_COLORS[c.outcome]} variant="light">
                        {t(`study_build.preview.outcomes.${c.outcome}`)}
                      </Badge>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">{c.message}</Text>
                      {c.external.length > 0 && (
                        <Text size="xs" c="dimmed">
                          {t("study_build.preview.external", { refs: c.external.join(", ") })}
                        </Text>
                      )}
                    </Table.Td>
                  </Table.Tr>
                )
              })}
            </Table.Tbody>
          </Table>
        )}
      </Paper>
    </Stack>
  )
}

// 「プレビュー」のボタンと窓。開いたときにフォームの定義を読む（閉じると入力は消える）
export default function FormPreviewButton({ url, name }: { url: string; name: string | null }) {
  const t = useT()
  const [opened, setOpened] = useState(false)
  const [loaded, setLoaded] = useState<Loaded | null>(null)
  const [error, setError] = useState(false)

  const open = () => {
    setOpened(true)
    setLoaded(null)
    setError(false)
    fetch(url, { credentials: "same-origin", headers: { Accept: "application/json" } })
      .then((r) => (r.ok ? (r.json() as Promise<Loaded>) : Promise.reject(new Error(String(r.status)))))
      .then(setLoaded)
      .catch(() => setError(true))
  }

  return (
    <>
      <Button size="compact-xs" variant="light" onClick={open} data-testid="preview-open">
        {t("study_build.preview.button")}
      </Button>
      <Modal
        opened={opened}
        onClose={() => setOpened(false)}
        size="80rem"
        title={t("study_build.preview.title", { name: name ?? "", label: loaded?.form.version ?? "" })}
      >
        <div data-testid="preview-modal">
          {error && (
            <Alert color="red" variant="light">
              {t("study_build.preview.load_failed")}
            </Alert>
          )}
          {!error && !loaded && <Loader size="sm" />}
          {loaded && <PreviewBody url={url} loaded={loaded} />}
        </div>
      </Modal>
    </>
  )
}
