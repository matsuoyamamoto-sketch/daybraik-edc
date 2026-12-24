// 監査証跡の画面の見出しとタブ（試験・全体で題と説明を変える）。actions: 見出しの右の操作（監査証跡・アクセスログの「出力」。15-6）
import type { ReactNode } from "react"
import PageHeader from "@/components/PageHeader"
import AuditTabs from "@/components/audit/AuditTabs"
import { useT } from "@/lib/i18n"
import type { AuditTabs as AuditTabsProps } from "@/types/audit"

export default function AuditHeader({ scope, tabs, actions }: { scope: "study" | "global"; tabs: AuditTabsProps; actions?: ReactNode }) {
  const t = useT()
  return (
    <>
      <PageHeader
        title={scope === "global" ? t("audit.global_title") : t("audit.title")}
        description={scope === "global" ? t("audit.global_intro") : t("audit.intro")}
        actions={actions}
      />
      <AuditTabs tabs={tabs} />
    </>
  )
}
