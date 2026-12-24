// 画面編集（DS-03 決定 3・10。2026-12-12 のユーザーの選択）の「編集中」: その PC のブラウザ（localStorage）に、利用者と試験ごとに
// 基準の改訂の番号といっしょに残す。別の改訂ができたら古い（stale）として適用させない。適用したら（サーバの applied_from）消す
import { createContext, useCallback, useContext, useEffect, useState } from "react"
import type { ElementEdit, SpecEditProps, SpecEdits, TextPair } from "@/types/spec_view"

type StoredEdits = { revision: number; edits: SpecEdits }

function loadStored(key: string): StoredEdits | null {
  try {
    const raw = window.localStorage.getItem(key)
    if (!raw) return null
    const value = JSON.parse(raw) as StoredEdits
    if (typeof value?.revision !== "number" || typeof value.edits !== "object" || value.edits === null) return null
    return value
  } catch {
    return null
  }
}

function saveStored(key: string, value: StoredEdits | null) {
  try {
    if (!value || Object.keys(value.edits).length === 0) window.localStorage.removeItem(key)
    else window.localStorage.setItem(key, JSON.stringify(value))
  } catch {
    // ブラウザが保存を許さないとき（容量・プライベートモード）は、画面を開いている間だけ残す
  }
}

// ためた直し。stale: 別の改訂を基にした直し（適用できない）
export function useSpecEdits(edit: SpecEditProps | null) {
  const key = edit?.storage_key ?? ""
  const [stored, setStored] = useState<StoredEdits | null>(() => {
    if (!edit) return null
    const found = loadStored(key)
    if (found && edit.applied_from != null && found.revision === edit.applied_from) {
      saveStored(key, null)
      return null
    }
    return found
  })
  useEffect(() => {
    if (edit) saveStored(key, stored)
  }, [key, stored])

  const put = useCallback(
    (elementKey: string, attrs: ElementEdit | null) => {
      if (!edit) return
      setStored((prev) => {
        const edits = { ...(prev && prev.revision === edit.revision ? prev.edits : {}) }
        if (attrs && Object.keys(attrs).length > 0) edits[elementKey] = attrs
        else delete edits[elementKey]
        return { revision: edit.revision, edits }
      })
    },
    [edit?.revision],
  )
  const clear = useCallback(() => setStored(null), [])
  const edits = stored?.edits ?? {}
  return {
    edits,
    count: Object.keys(edits).length,
    stale: !!edit && !!stored && stored.revision !== edit.revision && Object.keys(edits).length > 0,
    baseRevision: stored?.revision ?? null,
    put,
    clear,
  }
}

// ---------------------------------------------------------------- 直しの作り方（今の値と比べて、変わった属性だけを残す）
export const emptyPair = (): TextPair => ({ ja: "", en: "" })
export const pairOf = (value: TextPair | null | undefined): TextPair => ({ ja: value?.ja ?? "", en: value?.en ?? "" })
const same = (a: TextPair | null | undefined, b: TextPair | null | undefined) => {
  const x = pairOf(a)
  const y = pairOf(b)
  return x.ja.trim() === y.ja.trim() && x.en.trim() === y.en.trim()
}
const blank = (p: TextPair) => p.ja.trim() === "" && p.en.trim() === ""
const trimmed = (p: TextPair): TextPair => ({ ja: p.ja.trim(), en: p.en.trim() })

// 多言語のテキストの直し。optional（ヘルプ・説明・見出し）は空で null（消す）。変わらなければ undefined
export function textEdit(original: TextPair | null, next: TextPair, optional = false): TextPair | null | undefined {
  if (same(original, next)) return undefined
  if (optional && blank(next)) return original ? null : undefined
  return trimmed(next)
}

export type RangeInput = { min: number | string; max: number | string }
const num = (v: number | string | undefined) => (typeof v === "number" && Number.isFinite(v) ? v : undefined)

export function rangeEdit(original: { min?: number; max?: number } | null, next: RangeInput) {
  const min = num(next.min)
  const max = num(next.max)
  const value = min === undefined && max === undefined ? null : { ...(min !== undefined && { min }), ...(max !== undefined && { max }) }
  const before = original ? { min: num(original.min), max: num(original.max) } : null
  const unchanged = value === null ? before === null : before !== null && before.min === min && before.max === max
  return unchanged ? undefined : value
}

// undefined の属性を落とす
export function compact(attrs: Record<string, unknown>): ElementEdit {
  return Object.fromEntries(Object.entries(attrs).filter(([, v]) => v !== undefined))
}

// ---------------------------------------------------------------- ビューアーの行の「編集」と「編集中」の印
export type EditContextValue = { enabled: boolean; pending: (key: string) => boolean; open: (key: string, name: string) => void }
export const SpecEditContext = createContext<EditContextValue>({ enabled: false, pending: () => false, open: () => undefined })
export const useSpecEditContext = () => useContext(SpecEditContext)
