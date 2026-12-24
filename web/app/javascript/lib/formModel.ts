// フォーム入力の画面の状態（未保存の入力）と、サーバに送る形（DataCapture::SaveForm・Draft と同じ形）。
// 値の正規化・検証・表示条件・自動計算はサーバが行う（ここでは「変えたか」「理由が要るか」だけを決める）
import type { FormDef, GroupDef, ItemDef, StoredCell, StoredRow } from "@/types/data_capture"

export type CellDraft = { value: string | string[] | null; notDone: boolean; reason: string }
export type Drafts = Record<string, CellDraft>

// 行。保存済みの行は id = 行番号。繰り返しでないグループは保存前も行 1（id "1"）。新しい行は id = 仮の名前（n1, n2 …）
// entryStatus・completedAt・completedBy は行ごとに入力完了にするフォーム（DS-05 決定 12）の保存済みの行だけ。
// reasonRequired は保存済みの値を変える・行を削除するのに理由が要るか（一度でも入力完了にした行・フォーム。DS-05 決定 13）
export type RowModel = {
  id: string
  rowNo: number | null
  isNew: boolean
  removed: boolean
  removeReason: string | null
  pendingRemoval: string | null
  entryStatus: "in_progress" | "complete" | null
  completedAt: string | null
  completedBy: string | null
  reasonRequired: boolean
}

export const newRow = (id: string): RowModel => ({
  id,
  rowNo: null,
  isNew: true,
  removed: false,
  removeReason: null,
  pendingRemoval: null,
  entryStatus: null,
  completedAt: null,
  completedBy: null,
  reasonRequired: false,
})
export type RowsModel = Record<string, RowModel[]>

type CellPayload = { value: string | string[] | null; not_done: boolean; reason: string }
type RowPayload = { row_no?: number; key?: string; removed?: boolean; values: Record<string, CellPayload> }

export const cellKey = (group: string, rowId: string, item: string) => `${group}.${rowId}.${item}`

export function initialRows(form: FormDef, stored: Record<string, StoredRow[]>): RowsModel {
  const out: RowsModel = {}
  for (const g of form.groups) {
    const list: RowModel[] = (stored[g.oid] ?? []).map((r) => ({
      id: String(r.row_no),
      rowNo: r.row_no,
      isNew: false,
      removed: r.removed,
      removeReason: r.remove_reason,
      pendingRemoval: null,
      entryStatus: r.entry_status ?? null,
      completedAt: r.completed_at ?? null,
      completedBy: r.completed_by ?? null,
      reasonRequired: r.reason_required === true,
    }))
    if (!g.repeating && list.length === 0) list.push({ ...newRow("1"), rowNo: 1, isNew: false })
    out[g.oid] = list
  }
  return out
}

// 1 行の保存の後（行ごとに入力完了にするフォーム。DS-05 決定 12）: 保存済みの行は読み直した値から作り直し、保存していない新しい行
// （保存した行を除く）は残す。ほかの行の未保存の入力（drafts）は呼ぶ側が残す
export function rowsAfterRowSave(
  form: FormDef,
  stored: Record<string, StoredRow[]>,
  prev: RowsModel,
  saved: { group: string; id: string },
): RowsModel {
  const out = initialRows(form, stored)
  for (const g of form.groups) {
    const keep = (prev[g.oid] ?? []).filter((r) => r.isNew && !(g.oid === saved.group && r.id === saved.id))
    out[g.oid] = [...(out[g.oid] ?? []), ...keep]
  }
  return out
}

// その行の未保存の入力を除く
export function dropRowDrafts(drafts: Drafts, group: string, rowId: string): Drafts {
  const prefix = `${group}.${rowId}.`
  return Object.fromEntries(Object.entries(drafts).filter(([k]) => !k.startsWith(prefix)))
}

export function storedCell(stored: Record<string, StoredRow[]>, group: string, row: RowModel, item: string): StoredCell | undefined {
  if (row.rowNo === null) return undefined
  return stored[group]?.find((r) => r.row_no === row.rowNo)?.values[item]
}

// 複数選択はコードの配列（定義の順）。保存済みは「A,B」
export function toList(value: string | string[] | null | undefined): string[] {
  if (Array.isArray(value)) return value
  return value ? value.split(",").filter((v) => v !== "") : []
}

export function sortCodes(codes: string[], item: ItemDef): string[] {
  const order = new Map((item.choices ?? []).map((c, i) => [c.code, i]))
  return [...new Set(codes)].sort((a, b) => (order.get(a) ?? 1e9) - (order.get(b) ?? 1e9))
}

function text(value: string | string[] | null | undefined): string {
  return Array.isArray(value) ? value.join(",") : (value ?? "").trim()
}

// 画面に出す値（未保存の入力があればそれ）
export function effective(
  draft: CellDraft | undefined,
  stored: StoredCell | undefined,
): { value: string | string[] | null; notDone: boolean } {
  if (draft) return { value: draft.value, notDone: draft.notDone }
  return { value: stored?.value ?? null, notDone: stored?.state === "not_done" }
}

export function hasContent(cell: { value: string | string[] | null; notDone: boolean }): boolean {
  return cell.notDone || text(cell.value) !== ""
}

// 保存済みと違うか
export function isChanged(draft: CellDraft | undefined, stored: StoredCell | undefined): boolean {
  if (!draft) return false
  const storedNotDone = stored?.state === "not_done"
  if (draft.notDone !== storedNotDone) return true
  if (draft.notDone) return false
  return text(draft.value) !== text(stored?.value ?? null)
}

// 理由が要るか（DS-05 決定 13、6.2）: 一度でも入力完了にした行・フォーム（rowReasonRequired）の保存済みの値を変える・消す・未実施に
// するとき。一時保存の間は要らない。入力必須の項目を新しく未実施にするときは、一時保存でも新しく付けるときも要る
export function needsReason(
  draft: CellDraft | undefined,
  stored: StoredCell | undefined,
  opts: { rowReasonRequired: boolean; itemRequired: boolean },
): boolean {
  if (!draft || !isChanged(draft, stored)) return false
  if (draft.notDone && stored?.state !== "not_done" && opts.itemRequired) return true
  return stored !== undefined && opts.rowReasonRequired
}

type ReasonKind = "change" | "not_done" | "clear"
export function reasonKind(draft: CellDraft, stored: StoredCell | undefined): ReasonKind {
  if (draft.notDone) return "not_done"
  if (stored && text(draft.value) === "") return "clear"
  return "change"
}

function inputItems(group: GroupDef): ItemDef[] {
  return group.items.filter((i) => !i.derivation)
}

// サーバに送る行（save: 変えた値だけ。新しい行は入力した値すべて。evaluate: 入力した値すべてと削除の印）
export function rowsPayload(
  form: FormDef,
  rows: RowsModel,
  drafts: Drafts,
  stored: Record<string, StoredRow[]>,
  mode: "save" | "evaluate",
): Record<string, RowPayload[]> {
  const out: Record<string, RowPayload[]> = {}
  for (const g of form.groups) {
    const list: RowPayload[] = []
    for (const row of rows[g.oid] ?? []) {
      if (row.removed) continue
      if (row.pendingRemoval !== null) {
        if (mode === "evaluate" && row.rowNo !== null) list.push({ row_no: row.rowNo, removed: true, values: {} })
        continue
      }
      const values: Record<string, CellPayload> = {}
      for (const item of inputItems(g)) {
        const draft = drafts[cellKey(g.oid, row.id, item.oid)]
        if (!draft) continue
        if (mode === "save" && !row.isNew && !isChanged(draft, storedCell(stored, g.oid, row, item.oid))) continue
        values[item.oid] = { value: draft.notDone ? null : draft.value, not_done: draft.notDone, reason: draft.reason.trim() }
      }
      if (row.isNew) {
        list.push({ key: row.id, values })
      } else if (Object.keys(values).length > 0 && row.rowNo !== null) {
        list.push({ row_no: row.rowNo, values })
      }
    }
    if (list.length > 0) out[g.oid] = list
  }
  return out
}

export function removalsPayload(rows: RowsModel): { group: string; row_no: number; reason: string }[] {
  const out: { group: string; row_no: number; reason: string }[] = []
  for (const [group, list] of Object.entries(rows)) {
    for (const row of list) {
      if (row.pendingRemoval !== null && row.rowNo !== null) out.push({ group, row_no: row.rowNo, reason: row.pendingRemoval })
    }
  }
  return out
}

// 保存していない入力があるか（画面を離れるときの確認）
export function isDirty(form: FormDef, rows: RowsModel, drafts: Drafts, stored: Record<string, StoredRow[]>): boolean {
  return form.groups.some((g) => (rows[g.oid] ?? []).some((row) => isRowDirty(g, row, drafts, stored)))
}

// その行に保存していない入力（値・削除の印）があるか（ログ形式の行をしぼっても隠さない。DS-05 13 章）
export function isRowDirty(group: GroupDef, row: RowModel, drafts: Drafts, stored: Record<string, StoredRow[]>): boolean {
  if (row.pendingRemoval !== null) return true
  return inputItems(group).some((item) => {
    const draft = drafts[cellKey(group.oid, row.id, item.oid)]
    if (!draft) return false
    return row.isNew ? hasContent(draft) : isChanged(draft, storedCell(stored, group.oid, row, item.oid))
  })
}

export function nextRowKey(rows: RowsModel): string {
  let n = 0
  for (const list of Object.values(rows)) {
    for (const row of list) {
      const m = /^n(\d+)$/.exec(row.id)
      if (m) n = Math.max(n, Number(m[1]))
    }
  }
  return `n${n + 1}`
}
