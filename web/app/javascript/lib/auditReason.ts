// 監査証跡の理由の表示（DS-05 決定 13）: 入力完了にする前の値の変更と行の削除は理由を求めないため、理由のない記録には
// 「入力完了の前（理由は不要）」と出す（DB が、入力完了にした後の変更・削除を理由なしでは断る）
const WITHOUT_REASON_BEFORE_COMPLETE = new Set(["item_data.update", "item_group_row.remove"])

export function reasonLabel(action: string, reason: string | null | undefined, t: (key: string) => string): string | null {
  if (reason) return reason
  return WITHOUT_REASON_BEFORE_COMPLETE.has(action) ? t("form.reason_before_complete") : null
}
