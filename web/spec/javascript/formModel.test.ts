// フォーム入力の画面の状態（lib/formModel.ts）: 変えたか・理由が要るか・サーバに送る形
import { describe, expect, it } from "vitest"
import {
  cellKey,
  initialRows,
  isChanged,
  isDirty,
  needsReason,
  newRow,
  nextRowKey,
  reasonKind,
  removalsPayload,
  rowsPayload,
  sortCodes,
  type CellDraft,
} from "@/lib/formModel"
import type { FormDef, ItemDef, StoredRow } from "@/types/data_capture"

const item = (oid: string, extra: Partial<ItemDef> = {}): ItemDef => ({
  oid,
  label: oid,
  data_type: "text",
  required: false,
  control: "auto",
  unit: null,
  help: null,
  length: null,
  significant_digits: null,
  range: null,
  show_if: null,
  derivation: null,
  retired: false,
  choices: null,
  ...extra,
})

const form: FormDef = {
  oid: "VS",
  name: "Vital",
  instructions: null,
  version: "u1",
  groups: [
    { oid: "VS", label: null, repeating: false, layout: "vertical", items: [item("HEIGHT"), item("WEIGHT"), item("BMI", { derivation: "x" })] },
    { oid: "AE", label: null, repeating: true, layout: "table", items: [item("TERM"), item("SEV")] },
  ],
}

const stored: Record<string, StoredRow[]> = {
  AE: [
    { id: "1", row_no: 1, removed: false, remove_reason: null, values: { TERM: { value: "頭痛", state: "value", source: "entry", version: 1 } } },
    { id: "2", row_no: 2, removed: true, remove_reason: "重複", values: {} },
  ],
}

const draft = (value: string | string[] | null, notDone = false, reason = ""): CellDraft => ({ value, notDone, reason })

describe("initialRows", () => {
  it("繰り返しでないグループは保存前も行 1、繰り返しは保存済みの行", () => {
    const rows = initialRows(form, stored)
    expect(rows.VS).toEqual([{ ...newRow("1"), rowNo: 1, isNew: false }])
    expect(rows.AE.map((r) => [r.id, r.removed])).toEqual([
      ["1", false],
      ["2", true],
    ])
  })
})

describe("isChanged / needsReason / reasonKind", () => {
  const sc = stored.AE[0].values.TERM
  it("同じ値は変更ではなく、前後の空白は無視する", () => {
    expect(isChanged(draft(" 頭痛 "), sc)).toBe(false)
    expect(isChanged(draft("発熱"), sc)).toBe(true)
  })
  const done = { rowReasonRequired: true, itemRequired: false } // 一度でも入力完了にした行・フォーム
  const temp = { rowReasonRequired: false, itemRequired: false } // 一時保存の間
  it("入力完了にした後は、保存済みの値を変える・消す・未実施にするときに理由が要る（DS-05 決定 13）", () => {
    expect(needsReason(draft("発熱"), sc, done)).toBe(true)
    expect(needsReason(draft(""), sc, done)).toBe(true)
    expect(needsReason(draft(null, true), sc, done)).toBe(true)
    expect(needsReason(draft(" 頭痛 "), sc, done)).toBe(false) // 変えていない
    expect(reasonKind(draft("発熱"), sc)).toBe("change")
    expect(reasonKind(draft(""), sc)).toBe("clear")
    expect(reasonKind(draft(null, true), sc)).toBe("not_done")
  })
  it("一時保存の間は、保存済みの値を変える・消すときも理由が要らない", () => {
    expect(needsReason(draft("発熱"), sc, temp)).toBe(false)
    expect(needsReason(draft(""), sc, temp)).toBe(false)
    expect(needsReason(draft(null, true), sc, temp)).toBe(false) // 入力必須でない項目の未実施
  })
  it("新しい値は理由が要らない。未実施は入力必須の項目だけ、一時保存でも新しく付けるときも理由が要る", () => {
    expect(needsReason(draft("170"), undefined, done)).toBe(false)
    expect(needsReason(draft(null, true), undefined, temp)).toBe(false)
    expect(needsReason(draft(null, true), undefined, { ...temp, itemRequired: true })).toBe(true)
    expect(needsReason(draft(null, true), sc, { ...temp, itemRequired: true })).toBe(true)
    // すでに未実施の値を値に戻すのは、一時保存の間は要らない
    const nd = { value: null, state: "not_done" as const, source: "entry", version: 1 }
    expect(needsReason(draft("発熱"), nd, { ...temp, itemRequired: true })).toBe(false)
    expect(needsReason(draft(null, true), nd, { ...temp, itemRequired: true })).toBe(false)
  })
})

describe("rowsPayload / removalsPayload / isDirty", () => {
  it("save は変えた値だけ、新しい行は仮の名前で送り、削除の印の行は removals に入る", () => {
    const rows = initialRows(form, stored)
    rows.AE.push(newRow("n1"))
    rows.AE[0] = { ...rows.AE[0], pendingRemoval: "誤登録" }
    const drafts = {
      [cellKey("VS", "1", "HEIGHT")]: draft("170"),
      [cellKey("VS", "1", "WEIGHT")]: draft(null),
      [cellKey("VS", "1", "BMI")]: draft("99"),
      [cellKey("AE", "n1", "TERM")]: draft("発熱"),
    }
    expect(rowsPayload(form, rows, drafts, stored, "save")).toEqual({
      VS: [{ row_no: 1, values: { HEIGHT: { value: "170", not_done: false, reason: "" } } }],
      AE: [{ key: "n1", values: { TERM: { value: "発熱", not_done: false, reason: "" } } }],
    })
    expect(rowsPayload(form, rows, drafts, stored, "evaluate").AE).toEqual([
      { row_no: 1, removed: true, values: {} },
      { key: "n1", values: { TERM: { value: "発熱", not_done: false, reason: "" } } },
    ])
    expect(removalsPayload(rows)).toEqual([{ group: "AE", row_no: 1, reason: "誤登録" }])
    expect(isDirty(form, rows, drafts, stored)).toBe(true)
  })

  it("値を元に戻せば未保存の入力はない", () => {
    const rows = initialRows(form, stored)
    expect(isDirty(form, rows, { [cellKey("AE", "1", "TERM")]: draft("頭痛") }, stored)).toBe(false)
  })
})

describe("sortCodes / nextRowKey", () => {
  it("複数選択は定義の順に並べ、重複を除く", () => {
    const multi = item("SYM", { choices: ["A", "B", "C"].map((code) => ({ code, label: code, retired: false })) })
    expect(sortCodes(["C", "A", "C"], multi)).toEqual(["A", "C"])
  })
  it("新しい行の仮の名前は n の連番", () => {
    const rows = initialRows(form, stored)
    expect(nextRowKey(rows)).toBe("n1")
    rows.AE.push(newRow("n3"))
    expect(nextRowKey(rows)).toBe("n4")
  })
})
