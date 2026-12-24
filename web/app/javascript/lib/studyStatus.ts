// 試験の状態の色（終了とアーカイブの画面と、試験の一覧。段階 24-1 で Lifecycle/Index から移した）
import type { StudyStatus } from "@/types/lifecycle"

export const STUDY_STATUS_COLORS: Record<StudyStatus, string> = { setup: "gray", active: "blue", closed: "orange", archived: "teal", disposed: "gray" }
