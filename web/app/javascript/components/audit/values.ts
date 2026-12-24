// 監査証跡の変更前・変更後の値の表し方。項目の値（{ value, state }）は値か「未実施」「（空）」、ほかは JSON
// （DB の記録（05_subjects.sql の item_data の監査）は版 version と、変更後は値の出所 source も持つ。2026-12-19 の OQ-SYS-07 で
// 見つけた: これらを項目の値のキーに数えないと、値の入力・変更がいつも JSON で出ていた）
import type { Translate } from "@/lib/i18n"

const ITEM_KEYS = new Set(["value", "state", "source", "version"])

export function isItemValue(v: unknown): v is { value?: unknown; state?: string } {
  if (v === null || typeof v !== "object" || Array.isArray(v)) return false
  const keys = Object.keys(v)
  return keys.length > 0 && keys.every((k) => ITEM_KEYS.has(k))
}

export function valueText(v: unknown, t: Translate, pretty = false): string {
  if (v === null || v === undefined) return "-"
  if (isItemValue(v)) {
    if (v.state === "not_done") return t("audit.trail.not_done")
    if (v.value === null || v.value === undefined || v.value === "") return t("audit.trail.empty_value")
    return String(v.value)
  }
  if (typeof v === "string") return v
  return pretty ? JSON.stringify(v, null, 2) : JSON.stringify(v)
}
