// 全体の監査証跡の画面の「出力」のタブ（15-6。2026-12-16 のユーザーの決定）: 監査証跡・アクセスログのタブの「出力」から今の絞り込みで
// 依頼した、全体（試験に属さない記録）の出力の自分の依頼の一覧とダウンロード（試験の出力の画面と同じ一覧。ExportJobsTable）
import { Text } from "@mantine/core"
import ExportJobsTable from "@/components/ExportJobsTable"
import AuditHeader from "@/components/audit/AuditHeader"
import { useT } from "@/lib/i18n"
import type { AuditExportsProps } from "@/types/audit"

export default function AuditExports({ scope, tabs, jobs, poll }: AuditExportsProps) {
  const t = useT()
  return (
    <>
      <AuditHeader scope={scope} tabs={tabs} />
      <Text size="sm" c="dimmed" mb="md" data-testid="global-exports-lead">
        {t("exports.global_lead")}
      </Text>
      <ExportJobsTable jobs={jobs} poll={poll} />
    </>
  )
}
