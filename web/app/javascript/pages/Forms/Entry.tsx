// フォーム入力（DS-05 6 章、10 章、13 章）。定義の版で描画し、表示条件（show_if）と自動計算（derivation）は入力のたびに
// サーバで評価する（evaluate。保存のときにもサーバが再評価）。未実施・変更の理由・繰り返しの行・入力完了と取り消し・値の履歴。
// 保存していない入力があるときは、画面を離れる前に確かめる。フリーズ・ロックのメニューと表示、SDV の印とバー、フォーム単位の署名（DS-10）。
// ログ形式（繰り返しグループ）は上の帯で行をしぼり、行をたためる（LogRows）。クエリの一覧から来たら、その項目まで動かして目立たせる。
// log の Visit のフォーム（row_level。DS-05 決定 12）は行（1 事象）ごとに一時保存・入力完了・取り消し・削除し、下のボタンを出さない。
// 1 行の保存の後もほかの行の未保存の入力は残す（preserveState と rowsAfterRowSave）
import { Link, router } from "@inertiajs/react"
import { Alert, Anchor, Badge, Box, Button, Card, Divider, Group, Paper, Stack, Text, Textarea, Title } from "@mantine/core"
import {
  IconAlertTriangle,
  IconArrowLeft,
  IconArrowRight,
  IconCheck,
  IconDeviceFloppy,
  IconPlus,
  IconRefresh,
  IconRotate,
  IconTrash,
} from "@tabler/icons-react"
import { useCallback, useEffect, useMemo, useRef, useState } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import { HistoryModal, type HistoryTarget } from "@/components/form/HistoryModal"
import { ItemField } from "@/components/form/ItemField"
import { displayValue, LogRows, summaryItems, type LogRow } from "@/components/form/LogRows"
import Note from "@/components/Note"
import QueryPanel, { QUERY_PANEL_WIDTH } from "@/components/queries/QueryPanel"
import { useQuerySplit } from "@/hooks/useQuerySplit"
import { LockBanner, LockMenuButton } from "@/components/review/LockControls"
import { SdvBar, SdvMarkControl, SdvModifiedNote, SdvRevokeModal } from "@/components/review/Sdv"
import SignatureCard from "@/components/review/SignatureCard"
import { FormStatusBadge } from "@/components/StatusBadge"
import { usePageErrors } from "@/hooks/usePageErrors"
import { useSending } from "@/hooks/useSending"
import { useUnsavedChangesGuard } from "@/hooks/useUnsavedChangesGuard"
import {
  cellKey,
  effective,
  hasContent,
  initialRows,
  isDirty,
  dropRowDrafts,
  isRowDirty,
  needsReason,
  newRow,
  nextRowKey,
  removalsPayload,
  rowsAfterRowSave,
  rowsPayload,
  storedCell,
  type CellDraft,
  type Drafts,
  type RowModel,
  type RowsModel,
} from "@/lib/formModel"
import { postJson } from "@/lib/http"
import { useT } from "@/lib/i18n"
import type { CheckWarning, FormEntryProps, GroupDef, LogicResult, StoredRow } from "@/types/data_capture"
import type { QueryPanelTarget } from "@/types/queries"
import type { SdvMark } from "@/types/review"
import PageTitle from "@/components/PageTitle"

const EVALUATE_DELAY_MS = 350
// 新しく足した行・保存していない入力のある行は開いて出す（保存済みの行はたたむ。2026-12-13 のユーザーの選択）
const openUnsaved = (row: LogRow) => row.unsaved

export default function FormEntry(props: FormEntryProps) {
  const { form, form_instance: fi, rows: stored, can_edit: canEdit, urls } = props
  const rowLevel = props.row_level
  const t = useT()
  const errors = usePageErrors()
  const [rows, setRows] = useState<RowsModel>(() => initialRows(form, stored))
  const [drafts, setDrafts] = useState<Drafts>({})
  const [logic, setLogic] = useState<LogicResult>(props.logic)
  const [evalFailed, setEvalFailed] = useState(false)
  const { sending: saving, post } = useSending()
  const [history, setHistory] = useState<HistoryTarget | null>(null)
  const [removeTarget, setRemoveTarget] = useState<{ group: string; row: RowModel } | null>(null)
  const [removeReason, setRemoveReason] = useState("")
  // 削除の理由は、一度でも入力完了にした行（行ごとでないフォームはフォーム）だけ要る（DS-05 決定 13）
  const removeReasonRequired = removeTarget?.row.reasonRequired === true
  const [reopenOpen, setReopenOpen] = useState(false)
  const [reopenReason, setReopenReason] = useState("")
  const [confirmReopenOpen, setConfirmReopenOpen] = useState(false)
  const [confirmCompleteOpen, setConfirmCompleteOpen] = useState(false)
  // 行ごとの入力完了（DS-05 決定 12）: 取り消す行・入力完了を確かめる行・最後に送った行（必須が空になる確認で送り直す）・保存した行（開いて出す）
  const [reopenRow, setReopenRow] = useState<{ group: string; row: RowModel } | null>(null)
  const [completeRow, setCompleteRow] = useState<{ group: string; row: RowModel } | null>(null)
  const lastRowSubmit = useRef<{ group: string; row: RowModel; complete: boolean } | null>(null)
  const [justSaved, setJustSaved] = useState<string | null>(null)
  // クエリのやりとりのパネル（DS-07 決定 13）。一覧の「フォームを開く」から来たら（?query=）そのクエリを開く
  const queries = props.queries
  const [queryTarget, setQueryTarget] = useState<QueryPanelTarget | null>(() =>
    queries?.open_query ? { kind: "query", id: queries.open_query } : null,
  )
  // 一覧から来たクエリの項目（"グループ.行番号.項目"）。その行を開いて項目まで動かし、パネルを開いている間は目立たせる
  const focusCell = queries?.open_query_cell ?? null
  const focusing = focusCell !== null && queryTarget?.kind === "query" && queryTarget.id === queries?.open_query
  useEffect(() => {
    if (focusCell === null) return
    const el = document.querySelector(`[data-cell="${focusCell}"]`) // OID と行番号だけなので、そのまま選べる
    el?.scrollIntoView?.({ block: "center" })
  }, [focusCell])

  // SDV（DS-10 5 章）: 選んだ項目（item_data の ID）と、取り消す印
  const review = props.review
  const sdv = review.sdv
  const [sdvSelected, setSdvSelected] = useState<number[]>([])
  const [revokeMark, setRevokeMark] = useState<SdvMark | null>(null)
  const toggleSdv = (id: number) => setSdvSelected((prev) => (prev.includes(id) ? prev.filter((x) => x !== id) : [...prev, id]))

  const dirty = useMemo(() => isDirty(form, rows, drafts, stored), [form, rows, drafts, stored])
  const { allowLeave } = useUnsavedChangesGuard(dirty, t)
  const hidden = useMemo(() => new Set(logic.hidden), [logic])
  // エディットチェックの警告（保存済みの値の fail の判定。DS-06 9 章）。入力完了でクエリになるのは、まだクエリのないもの
  const checkWarnings = useMemo(() => {
    const byKey: Record<string, CheckWarning[]> = {}
    for (const w of props.checks.warnings) (byKey[w.key] ??= []).push(w)
    return byKey
  }, [props.checks.warnings])
  const pendingQueries = props.checks.warnings.filter((w) => w.query === null).length
  // その行の、入力完了でクエリになる警告の数
  const rowPendingQueries = (group: string, row: RowModel) =>
    row.rowNo === null ? 0 : props.checks.warnings.filter((w) => w.query === null && w.key.startsWith(`${group}.${row.rowNo}.`)).length

  // ------------------------------------------------------------ 表示条件・自動計算の再評価（入力が止まってから）
  const evalPayload = useMemo(() => JSON.stringify(rowsPayload(form, rows, drafts, stored, "evaluate")), [form, rows, drafts, stored])
  const firstEval = useRef(true)
  useEffect(() => {
    if (firstEval.current) {
      firstEval.current = false
      return
    }
    const controller = new AbortController()
    const timer = window.setTimeout(() => {
      postJson<LogicResult>(urls.evaluate, { rows: JSON.parse(evalPayload) as unknown }, { signal: controller.signal })
        .then((result) => {
          setLogic(result)
          setEvalFailed(false)
        })
        .catch((e: unknown) => {
          if (!(e instanceof DOMException && e.name === "AbortError")) setEvalFailed(true)
        })
    }, EVALUATE_DELAY_MS)
    return () => {
      window.clearTimeout(timer)
      controller.abort()
    }
  }, [evalPayload, urls.evaluate])

  // ------------------------------------------------------------ 入力
  const change = useCallback((key: string, base: { value: string | string[] | null; notDone: boolean }, next: Partial<CellDraft>) => {
    setDrafts((prev) => {
      const current: CellDraft = prev[key] ?? { value: base.value, notDone: base.notDone, reason: "" }
      return { ...prev, [key]: { ...current, ...next } }
    })
  }, [])

  const addRow = (group: string) => {
    setRows((prev) => {
      const id = nextRowKey(prev)
      return {
        ...prev,
        [group]: [...(prev[group] ?? []), newRow(id)],
      }
    })
  }

  const removeRow = (group: string, row: RowModel, reason: string | null) => {
    setRows((prev) => ({
      ...prev,
      [group]: row.isNew
        ? (prev[group] ?? []).filter((r) => r.id !== row.id)
        : (prev[group] ?? []).map((r) => (r.id === row.id ? { ...r, pendingRemoval: reason } : r)),
    }))
  }

  // ------------------------------------------------------------ 保存・入力完了・取り消し
  // 送信（POST）は画面を離れる確認の対象外（成功すると画面を読み直し、未保存の入力は空になる）
  const submit = (opts: { complete?: boolean; confirmReopen?: boolean } = {}) => {
    post(
      urls.save,
      {
        lock_version: fi?.lock_version ?? null,
        rows: rowsPayload(form, rows, drafts, stored, "save"),
        removals: removalsPayload(rows),
        complete: opts.complete === true,
        confirm_reopen: opts.confirmReopen === true,
      },
      {
        preserveScroll: true,
        preserveState: "errors",
      },
    )
  }

  // 行ごとの保存（DS-05 決定 12）。送るのはその行の値だけ。成功したら、その行の未保存の入力を除き、ほかの行の入力は残す
  const afterRowSave = (group: string, row: RowModel, page: { props: unknown }, keepOpen = true) => {
    const next = (page.props as FormEntryProps).rows as Record<string, StoredRow[]>
    setDrafts((prev) => dropRowDrafts(prev, group, row.id))
    setRows((prev) => rowsAfterRowSave(form, next, prev, { group, id: row.id }))
    if (!keepOpen) return
    const before = new Set((stored[group] ?? []).map((r) => r.row_no))
    const rowNo = row.rowNo ?? (next[group] ?? []).map((r) => r.row_no).find((n) => !before.has(n))
    if (rowNo !== undefined) setJustSaved(`${group}.${rowNo}`)
  }

  const submitRow = (group: string, row: RowModel, opts: { complete?: boolean; confirmReopen?: boolean } = {}) => {
    lastRowSubmit.current = { group, row, complete: opts.complete === true }
    const only = { [group]: (rows[group] ?? []).filter((r) => r.id === row.id) }
    post(
      urls.save,
      {
        lock_version: fi?.lock_version ?? null,
        rows: rowsPayload(form, only, drafts, stored, "save"),
        removals: [],
        complete: opts.complete === true,
        confirm_reopen: opts.confirmReopen === true,
        row: row.rowNo !== null ? { group, row_no: row.rowNo } : { group, key: row.id },
      },
      {
        preserveScroll: true,
        preserveState: true,
        onSuccess: (page) => afterRowSave(group, row, page),
      },
    )
  }

  // 行の削除（行ごとのフォームは、理由を入れたらすぐ削除する）
  const removeRowNow = (group: string, row: RowModel, reason: string) => {
    post(
      urls.save,
      { lock_version: fi?.lock_version ?? null, rows: {}, removals: [{ group, row_no: row.rowNo, reason }] },
      {
        preserveScroll: true,
        preserveState: true,
        onSuccess: (page) => afterRowSave(group, row, page, false),
      },
    )
  }

  const completeRowClick = (group: string, row: RowModel) => {
    if (rowPendingQueries(group, row) > 0) {
      setCompleteRow({ group, row })
      setConfirmCompleteOpen(true)
    } else {
      submitRow(group, row, { complete: true })
    }
  }

  useEffect(() => {
    if (errors.confirm_reopen) setConfirmReopenOpen(true)
  }, [errors])

  const reopen = () => {
    const target = reopenRow
    if (target) {
      router.post(
        urls.reopen,
        { lock_version: fi?.lock_version, reason: reopenReason, row: { group: target.group, row_no: target.row.rowNo } },
        { preserveScroll: true, preserveState: true, onSuccess: (page) => afterRowSave(target.group, target.row, page) },
      )
    } else {
      router.post(urls.reopen, { lock_version: fi?.lock_version, reason: reopenReason }, { preserveScroll: true, preserveState: "errors" })
    }
    setReopenOpen(false)
  }

  const reload = () => {
    allowLeave()
    router.visit(window.location.pathname, { preserveState: false, preserveScroll: false })
  }

  const complete = fi?.entry_status === "complete"
  const cellErrors = Object.keys(errors).filter((k) => !["form", "stale", "confirm_reopen"].includes(k))

  // ------------------------------------------------------------ 描画
  const renderFields = (group: GroupDef, row: RowModel) => {
    const removedNow = row.removed || row.pendingRemoval !== null
    const fields = group.items.map((item) => {
      const key = cellKey(group.oid, row.id, item.oid)
      const sc = storedCell(stored, group.oid, row, item.oid)
      const draft = drafts[key]
      const cell = effective(draft, sc)
      const isHidden = hidden.has(key)
      const hiddenWithValue = isHidden && !item.derivation && hasContent(cell)
      if (isHidden && !hiddenWithValue) return null
      if (item.retired && !sc) return null
      // クエリは保存済みの行（削除していない）の項目に出せる。値のない項目にも出せる（DS-07 2 章）
      const rowStored = row.rowNo !== null && !row.removed && (stored[group.oid] ?? []).some((r) => r.row_no === row.rowNo)
      const queryCounts = queries && row.rowNo !== null ? queries.markers[`${group.oid}.${row.rowNo}.${item.oid}`] : undefined
      const sdvMark = sdv && row.rowNo !== null && !row.removed ? sdv.marks[`${group.oid}.${row.rowNo}.${item.oid}`] : undefined
      const openQueries =
        queries?.form_instance_id && row.rowNo !== null && (rowStored || queryCounts)
          ? () =>
              setQueryTarget({
                kind: "item",
                formInstanceId: queries.form_instance_id!,
                group: group.oid,
                row: row.rowNo!,
                item: item.oid,
                label: item.label ?? item.oid,
                canRaise: queries.can_raise && rowStored,
              })
          : undefined
      return (
        <ItemField
          key={key}
          item={item}
          value={cell.value}
          notDone={cell.notDone}
          draft={draft}
          stored={sc}
          reasonRequired={needsReason(draft, sc, { rowReasonRequired: row.reasonRequired, itemRequired: item.required })}
          derivedValue={item.derivation ? (key in logic.derived ? logic.derived[key] : (sc?.value ?? null)) : undefined}
          hiddenWithValue={hiddenWithValue}
          error={errors[key]}
          reasonError={errors[`${key}:reason`]}
          logicError={logic.errors[key]}
          checkWarnings={row.rowNo !== null ? checkWarnings[cellKey(group.oid, String(row.rowNo), item.oid)] : undefined}
          readOnly={!canEdit || removedNow}
          testId={key}
          highlight={focusing && key === focusCell}
          onChange={(next) => change(key, cell, next)}
          onHistory={
            sc && row.rowNo !== null
              ? () => setHistory({ group: group.oid, row: row.rowNo!, item: item.oid, label: item.label ?? item.oid })
              : undefined
          }
          queries={queryCounts}
          canRaiseQuery={Boolean(queries?.can_raise) && rowStored}
          onQueries={openQueries}
          sdv={
            sdvMark && sdv ? (
              <SdvMarkControl
                mark={sdvMark}
                canRecord={sdv.can_record}
                selected={sdvSelected.includes(sdvMark.item_data_id)}
                onToggle={() => toggleSdv(sdvMark.item_data_id)}
                onRevoke={() => setRevokeMark(sdvMark)}
                testId={key}
              />
            ) : undefined
          }
          sdvNote={sdvMark ? <SdvModifiedNote mark={sdvMark} /> : undefined}
        />
      )
    })
    // 項目はいつも縦に並べる（spec の layout: table も横に並べない。2026-12-13 のユーザーの選択。CRF 見本の描画は layout のまま）
    return <Stack gap="md">{fields}</Stack>
  }

  // ログ形式の 1 行: 要約（summary_items の値）・印の数（クエリ・誤りや警告・未入力）・探す文と、開いたときの中身
  const notDoneText = t("form.not_done")
  const listSep = t("common.comma")
  const logRow = (group: GroupDef, row: RowModel): LogRow => {
    const removedNow = row.removed || row.pendingRemoval !== null
    const texts: Record<string, string> = {}
    let problems = errors[`${group.oid}.${row.id}:remove`] ? 1 : 0
    let missing = 0
    let open = 0
    for (const item of group.items) {
      const key = cellKey(group.oid, row.id, item.oid)
      const sc = storedCell(stored, group.oid, row, item.oid)
      const cell = effective(drafts[key], sc)
      const isHidden = hidden.has(key)
      const value = item.derivation ? (key in logic.derived ? logic.derived[key] : (sc?.value ?? null)) : cell.value
      texts[item.oid] = isHidden && !hasContent(cell) ? "—" : displayValue(item, value, !item.derivation && cell.notDone, notDoneText, listSep)
      const counts = queries && row.rowNo !== null ? queries.markers[`${group.oid}.${row.rowNo}.${item.oid}`] : undefined
      if (counts) open += counts.open + counts.answered
      if (errors[key] || errors[`${key}:reason`]) problems += 1
      if (removedNow) continue
      if (logic.errors[key]) problems += 1
      if (row.rowNo !== null) problems += checkWarnings[cellKey(group.oid, String(row.rowNo), item.oid)]?.length ?? 0
      if (isHidden && !item.derivation && hasContent(cell)) problems += 1
      if (item.required && !isHidden && !item.derivation && !item.retired && !hasContent(cell)) missing += 1
    }
    const title = row.rowNo !== null ? t("form.row", { n: row.rowNo }) : t("form.new_row")
    return {
      id: row.id,
      title,
      summary: summaryItems(group).map((i) => texts[i.oid] ?? "—"),
      queries: open,
      problems,
      missing,
      unsaved: row.isNew || isRowDirty(group, row, drafts, stored),
      removed: removedNow,
      search: [title, ...Object.values(texts).filter((x) => x !== "—")].join(" ").toLowerCase(),
      status: rowLevel && !row.isNew && !removedNow ? row.entryStatus : null,
      actions: rowActions(group, row),
      notices: rowNotices(group, row),
      body: (
        <>
          {renderFields(group, row)}
          {rowButtons(group, row)}
        </>
      ),
    }
  }

  // 行ごとのフォームの行の下のボタン: 入力完了の取り消し（入力完了で未保存の入力がないとき）・一時保存・入力完了にする
  const rowButtons = (group: GroupDef, row: RowModel) => {
    if (!rowLevel || !canEdit || row.removed) return null
    const rowDirty = isRowDirty(group, row, drafts, stored)
    const done = row.entryStatus === "complete"
    return (
      <Group justify="flex-end" gap="sm" mt="xs" data-testid={`row-buttons-${group.oid}-${row.id}`}>
        {done && !rowDirty && (
          <Button
            size="xs"
            variant="default"
            leftSection={<IconRotate size={14} />}
            disabled={saving}
            onClick={() => {
              setReopenReason("")
              setReopenRow({ group: group.oid, row })
              setReopenOpen(true)
            }}
            data-testid={`row-reopen-${group.oid}-${row.id}`}
          >
            {t("form.row_reopen")}
          </Button>
        )}
        {done ? (
          // 入力完了の行の修正は、入力完了のまま保存する（「一時保存」は出さない。2026-12-15 のユーザーの決定）
          <Button
            size="xs"
            color="navy"
            leftSection={<IconCheck size={14} />}
            onClick={() => completeRowClick(group.oid, row)}
            loading={saving}
            disabled={!rowDirty}
            data-testid={`row-save-complete-${group.oid}-${row.id}`}
          >
            {t("form.row_save_complete")}
          </Button>
        ) : (
          <>
            <Button
              size="xs"
              variant="light"
              leftSection={<IconDeviceFloppy size={14} />}
              onClick={() => submitRow(group.oid, row)}
              loading={saving}
              disabled={!rowDirty}
              data-testid={`row-save-${group.oid}-${row.id}`}
            >
              {t("form.row_save")}
            </Button>
            <Button
              size="xs"
              color="navy"
              leftSection={<IconCheck size={14} />}
              onClick={() => completeRowClick(group.oid, row)}
              loading={saving}
              data-testid={`row-complete-${group.oid}-${row.id}`}
            >
              {t("form.row_complete")}
            </Button>
          </>
        )}
      </Group>
    )
  }

  // 保存できなかった行と、一覧から来たクエリの行は開いて出す
  const forceOpen = (group: GroupDef) => {
    const ids = new Set<string>()
    for (const k of Object.keys(errors)) {
      const m = new RegExp(`^${group.oid}\\.([^.:]+)[.:]`).exec(k)
      if (m) ids.add(m[1])
    }
    const [g, n] = (focusCell ?? "").split(".")
    if (g === group.oid && n) ids.add(n)
    const [sg, sn] = (justSaved ?? "").split(".")
    if (sg === group.oid && sn) ids.add(sn)
    return [...ids]
  }

  const rowActions = (group: GroupDef, row: RowModel) => (
    <>
      {canEdit && !row.removed && row.pendingRemoval === null && (
        <Button
          size="compact-xs"
          variant="subtle"
          color="red"
          leftSection={<IconTrash size={14} />}
          onClick={() => (row.isNew ? removeRow(group.oid, row, null) : (setRemoveReason(""), setRemoveTarget({ group: group.oid, row })))}
        >
          {t("form.remove_row")}
        </Button>
      )}
      {row.pendingRemoval !== null && (
        <Button
          size="compact-xs"
          variant="subtle"
          color="gray"
          leftSection={<IconRotate size={14} />}
          onClick={() => removeRow(group.oid, row, null)}
        >
          {t("form.undo_remove")}
        </Button>
      )}
    </>
  )

  const rowNotices = (group: GroupDef, row: RowModel) => (
    <>
      {row.removed && (
        <Alert color="gray" variant="light" py={6} mb="xs">
          {row.removeReason ? t("form.removed", { reason: row.removeReason }) : t("form.removed_no_reason")}
        </Alert>
      )}
      {rowLevel && !row.removed && row.entryStatus === "complete" && row.completedAt && (
        <Text size="xs" c="dimmed" data-testid={`row-completed-${group.oid}-${row.id}`}>
          {t("form.row_completed_by", { name: row.completedBy ?? "", at: new Date(row.completedAt).toLocaleString() })}
        </Text>
      )}
      {row.pendingRemoval !== null && (
        <Alert color="orange" variant="light" py={6} mb="xs">
          {row.pendingRemoval ? t("form.remove_pending", { reason: row.pendingRemoval }) : t("form.remove_pending_no_reason")}
        </Alert>
      )}
      {errors[`${group.oid}.${row.id}:remove`] && (
        <Alert color="red" variant="light" py={6} mb="xs">
          {errors[`${group.oid}.${row.id}:remove`]}
        </Alert>
      )}
    </>
  )

  // クエリの窓を開いている間は、本文が約 600px 残る広い画面では本文の右に窓の幅を空け、横に並べる（右の端の入力欄・SDV のチェックを
  // 隠さない。段階 24-3。幅はサイドバーを広げていれば 1400px 以上、たたんでいれば 1200px 以上。段階 24-4。2026-12-21 のユーザーの
  // 選択）。狭い画面では前と同じく重ねる
  const split = useQuerySplit(Boolean(queries) && queryTarget !== null)

  return (
    <Stack gap="md" pb={80} mr={split ? QUERY_PANEL_WIDTH : undefined} data-query-split={split || undefined} className="edc-query-split">
      <Group gap="lg">
        <Anchor component={Link} href={props.subject.href} size="sm">
          <Group gap={4}>
            <IconArrowLeft size={14} />
            {t("form.back", { subject_no: props.subject.subject_no })}
          </Group>
        </Anchor>
        {props.next_form && (
          <Anchor component={Link} href={props.next_form.href} size="sm" data-testid="form-next">
            <Group gap={4}>
              {t("form.next", { name: props.next_form.name })}
              <IconArrowRight size={14} />
            </Group>
          </Anchor>
        )}
        {sdv?.return_to && (
          <Anchor component={Link} href={sdv.return_to} size="sm" data-testid="sdv-back-to-list">
            <Group gap={4}>
              <IconArrowLeft size={14} />
              {t("sdv.back_to_list")}
            </Group>
          </Anchor>
        )}
      </Group>
      <Group justify="space-between" align="flex-end">
        <div>
          <Text c="dimmed" size="sm" className="edc-num">
            {props.subject.subject_no}
            {t("common.dot_wide")}
            {t("form.event", { name: props.event.name, n: props.event.repeat_no })}
          </Text>
          <Group gap="sm">
            <PageTitle>{form.name ?? form.oid}</PageTitle>
            <FormStatusBadge status={fi ? (complete ? "complete" : "in_progress") : "missing"} size="md" />
          </Group>
        </div>
        <Group gap="sm">
          <LockMenuButton menu={review.locks} />
          <Badge variant="light" color="cyan" size="lg">
            {t("form.version", { version: form.version })}
          </Badge>
        </Group>
      </Group>
      <LockBanner menu={review.locks} error={errors.locks} />
      {errors.sdv && (
        <Alert color="red" variant="light" icon={<IconAlertTriangle size={18} />} data-testid="sdv-error">
          {errors.sdv}
        </Alert>
      )}

      {/* 置いたままの説明は控えめなメモに（色付きのお知らせは誤り・警告だけ。段階 24-3） */}
      {form.instructions && <Note>{form.instructions}</Note>}
      {rowLevel && canEdit && <Note testId="form-row-level">{t("form.row_level_hint")}</Note>}
      {!canEdit && !review.lock_level && <Note color="gray">{t("form.read_only")}</Note>}
      {complete && fi?.completed_at && (
        <Text size="sm" c="dimmed">
          {t("form.completed_by", { name: fi.completed_by ?? "", at: new Date(fi.completed_at).toLocaleString() })}
        </Text>
      )}
      {errors.stale && (
        <Alert color="red" variant="light" icon={<IconAlertTriangle size={18} />} title={t("form.stale_title")} data-testid="form-stale">
          <Stack gap="xs" align="flex-start">
            <Text size="sm">{t("form.stale_body")}</Text>
            <Button size="xs" color="red" variant="light" leftSection={<IconRefresh size={14} />} onClick={reload}>
              {t("form.reload")}
            </Button>
          </Stack>
        </Alert>
      )}
      {errors.form && !errors.stale && !errors.confirm_reopen && (
        <Alert
          color="red"
          variant="light"
          icon={<IconAlertTriangle size={18} />}
          title={cellErrors.length > 0 ? t("form.errors_title") : undefined}
          data-testid="form-error"
        >
          {errors.form}
        </Alert>
      )}
      {evalFailed && (
        <Alert color="orange" variant="light" icon={<IconAlertTriangle size={18} />}>
          {t("form.eval_failed")}
        </Alert>
      )}

      {form.groups.map((group) => {
        const list = rows[group.oid] ?? []
        return (
          <Card key={group.oid} data-testid={`group-${group.oid}`}>
            {group.label && (
              <Title order={3} size="h4" mb="sm">
                {group.label}
              </Title>
            )}
            <Stack gap="sm">
              {group.repeating && list.length === 0 && (
                <Text c="dimmed" size="sm">
                  {t("form.no_rows")}
                </Text>
              )}
              {group.repeating ? (
                <LogRows
                  group={group.oid}
                  rows={list.map((row) => logRow(group, row))}
                  withQueries={Boolean(queries)}
                  initiallyOpen={openUnsaved}
                  forceOpen={forceOpen(group)}
                />
              ) : (
                list.map((row) => <div key={row.id}>{renderFields(group, row)}</div>)
              )}
              {group.repeating && canEdit && (
                <Group>
                  <Button size="xs" variant="light" leftSection={<IconPlus size={14} />} onClick={() => addRow(group.oid)}>
                    {t("form.add_row")}
                  </Button>
                </Group>
              )}
            </Stack>
          </Card>
        )
      })}

      {review.signature && (
        <SignatureCard
          card={review.signature}
          signUrl={review.urls.sign}
          firstReauth={review.reauth.first}
          title={t("signatures.card.title_form")}
        />
      )}

      {sdv && (!canEdit || rowLevel) && (
        <div style={{ position: "sticky", bottom: 0, zIndex: 10 }}>
          <SdvBar sdv={sdv} selected={sdvSelected} onClear={() => setSdvSelected([])} dirty={canEdit && dirty} />
        </div>
      )}
      {canEdit && !rowLevel && (
        <Paper withBorder p="sm" shadow="sm" pos="sticky" bottom={0} style={{ zIndex: 10 }}>
          {sdv && (
            <div style={{ marginBottom: 8 }}>
              <SdvBar sdv={sdv} selected={sdvSelected} onClear={() => setSdvSelected([])} dirty={dirty} />
            </div>
          )}
          <Group justify="flex-end" gap="sm">
            {/* 保存していない変更があることを左に出す（段階 24-3） */}
            {dirty && (
              <Group gap={6} wrap="nowrap" mr="auto" data-testid="form-dirty">
                <Box w={8} h={8} bg="orange.6" style={{ borderRadius: "50%" }} aria-hidden />
                <Text size="sm" c="orange.9">
                  {t("unsaved.title")}
                </Text>
              </Group>
            )}
            {complete && (
              <Button
                variant="default"
                leftSection={<IconRotate size={16} />}
                onClick={() => setReopenOpen(true)}
                disabled={dirty || saving}
              >
                {t("form.reopen")}
              </Button>
            )}
            <Divider orientation="vertical" />
            {complete ? (
              // 入力完了のフォームの修正は、入力完了のまま保存する（「一時保存」は出さない。2026-12-15 のユーザーの決定）
              <Button
                color="navy"
                leftSection={<IconCheck size={16} />}
                onClick={() => (pendingQueries > 0 ? setConfirmCompleteOpen(true) : submit({ complete: true }))}
                loading={saving}
                disabled={!dirty}
                data-testid="form-save-complete"
              >
                {t("form.save_complete")}
              </Button>
            ) : (
              <>
                <Button
                  variant="light"
                  leftSection={<IconDeviceFloppy size={16} />}
                  onClick={() => submit()}
                  loading={saving}
                  disabled={!dirty}
                  data-testid="form-save"
                >
                  {t("form.save")}
                </Button>
                <Button
                  color="navy"
                  leftSection={<IconCheck size={16} />}
                  onClick={() => (pendingQueries > 0 ? setConfirmCompleteOpen(true) : submit({ complete: true }))}
                  loading={saving}
                  data-testid="form-complete"
                >
                  {t("form.complete")}
                </Button>
              </>
            )}
          </Group>
        </Paper>
      )}

      <HistoryModal url={urls.history} target={history} onClose={() => setHistory(null)} />
      {sdv && <SdvRevokeModal sdv={sdv} mark={revokeMark} onClose={() => setRevokeMark(null)} />}
      {queries && (
        <QueryPanel
          target={queryTarget}
          threadsUrl={queries.urls.threads}
          raiseUrl={queries.urls.raise}
          checkTextUrl={queries.urls.check_text}
          onClose={() => setQueryTarget(null)}
        />
      )}

      <ConfirmModal
        opened={removeTarget !== null}
        onClose={() => setRemoveTarget(null)}
        title={t("form.remove_title")}
        okLabel={t(rowLevel ? "form.row_remove_submit" : "form.remove_submit")}
        okColor="red"
        disabled={removeReasonRequired && removeReason.trim().length < 2}
        onOk={() => {
          if (removeTarget && rowLevel) removeRowNow(removeTarget.group, removeTarget.row, removeReason.trim())
          else if (removeTarget) removeRow(removeTarget.group, removeTarget.row, removeReason.trim())
          setRemoveTarget(null)
        }}
        okTestId="row-remove-submit"
      >
        {removeReasonRequired ? (
          <Textarea
            label={t("form.remove_reason")}
            value={removeReason}
            onChange={(e) => setRemoveReason(e.currentTarget.value)}
            autosize
            minRows={2}
            withAsterisk
            data-testid="row-remove-reason"
          />
        ) : (
          <Text size="sm" data-testid="row-remove-no-reason">
            {t("form.remove_no_reason_body")}
          </Text>
        )}
      </ConfirmModal>

      <ConfirmModal
        opened={reopenOpen}
        onClose={() => setReopenOpen(false)}
        title={reopenRow ? t("form.row_reopen_title", { n: reopenRow.row.rowNo ?? "" }) : t("form.reopen_title")}
        okLabel={t("form.reopen_submit")}
        okColor="navy"
        disabled={reopenReason.trim().length < 2}
        onOk={reopen}
        okTestId="reopen-submit"
      >
        <Textarea
          label={t("form.reopen_reason")}
          value={reopenReason}
          onChange={(e) => setReopenReason(e.currentTarget.value)}
          autosize
          minRows={2}
          withAsterisk
        />
      </ConfirmModal>

      <ConfirmModal
        opened={confirmCompleteOpen}
        onClose={() => (setConfirmCompleteOpen(false), setCompleteRow(null))}
        title={t("form.confirm_complete_title")}
        cancelLabel={t("form.confirm_complete_back")}
        okLabel={t("form.confirm_complete_ok")}
        okColor="navy"
        onOk={() => {
          setConfirmCompleteOpen(false)
          if (completeRow) submitRow(completeRow.group, completeRow.row, { complete: true })
          else submit({ complete: true })
          setCompleteRow(null)
        }}
        okTestId="form-complete-confirm"
      >
        <Text size="sm">
          {t("form.confirm_complete_body", { n: completeRow ? rowPendingQueries(completeRow.group, completeRow.row) : pendingQueries })}
        </Text>
        {(completeRow
          ? isRowDirty(form.groups.find((g) => g.oid === completeRow.group)!, completeRow.row, drafts, stored)
          : dirty) && (
          <Text size="sm" c="dimmed">
            {t("form.confirm_complete_dirty")}
          </Text>
        )}
      </ConfirmModal>

      <ConfirmModal
        opened={confirmReopenOpen}
        onClose={() => setConfirmReopenOpen(false)}
        title={t("form.confirm_reopen_title")}
        okLabel={t("form.confirm_reopen_ok")}
        okColor="orange"
        onOk={() => {
          setConfirmReopenOpen(false)
          const last = lastRowSubmit.current
          if (rowLevel && last) submitRow(last.group, last.row, { confirmReopen: true, complete: last.complete })
          else submit({ confirmReopen: true })
        }}
        okTestId="confirm-reopen-ok"
      >
        <Alert color="orange" variant="light" icon={<IconAlertTriangle size={18} />}>
          {t(rowLevel ? "form.row_confirm_reopen_body" : "form.confirm_reopen_body")}
        </Alert>
      </ConfirmModal>
    </Stack>
  )
}
