// アーカイブの状態の色（全体のアーカイブの一覧と詳細。試験の「終了とアーカイブ」の画面と同じ色に、廃棄中・廃棄済みを足した）
import type { ArchiveStatus } from "@/types/lifecycle"

export const ARCHIVE_COLORS: Partial<Record<ArchiveStatus, string>> = {
  requested: "orange",
  built: "blue",
  verified: "teal",
  finalized: "indigo",
  purging: "orange",
  purged: "gray",
  disposing: "red",
  disposed: "dark",
  failed: "red",
  void: "gray",
}
