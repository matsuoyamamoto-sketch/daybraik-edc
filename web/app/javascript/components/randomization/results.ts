// リプレイ検証の結果の色（DS-09 10 章）
import type { VerificationRow } from "@/types/randomization"

export const RESULT_COLORS: Record<VerificationRow["result"], string> = { match: "teal", mismatch: "red", error: "orange" }
