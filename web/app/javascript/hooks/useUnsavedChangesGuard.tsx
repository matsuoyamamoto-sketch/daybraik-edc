// 未保存の変更があるときに画面を離れるのを止める（DS-05 10 章、URS-DAT-005）。
//   ブラウザを閉じる・ERB の画面へ移る … beforeunload（ブラウザの確認）
//   Inertia の画面の移動（GET）        … 確認のモーダル。「破棄して移動」で移る
// 保存などの送信（GET 以外）は止めない
import { router } from "@inertiajs/react"
import { modals } from "@mantine/modals"
import { useEffect, useRef } from "react"
import { Text } from "@mantine/core"
import type { Translate } from "@/lib/i18n"

export function useUnsavedChangesGuard(dirty: boolean, t: Translate) {
  const bypass = useRef(false)

  useEffect(() => {
    if (!dirty) return
    bypass.current = false
    const onBeforeUnload = (event: BeforeUnloadEvent) => {
      if (bypass.current) return
      event.preventDefault()
      event.returnValue = ""
    }
    window.addEventListener("beforeunload", onBeforeUnload)
    const off = router.on("before", (event) => {
      const visit = event.detail.visit
      if (bypass.current || visit.method !== "get") return
      event.preventDefault()
      modals.openConfirmModal({
        title: t("unsaved.title"),
        children: <Text size="sm">{t("unsaved.body")}</Text>,
        labels: { confirm: t("unsaved.leave"), cancel: t("unsaved.stay") },
        confirmProps: { color: "red" },
        onConfirm: () => {
          bypass.current = true
          router.visit(visit.url, { method: "get", preserveScroll: false })
        },
      })
      return false
    })
    return () => {
      window.removeEventListener("beforeunload", onBeforeUnload)
      off()
    }
  }, [dirty, t])

  // 保存の送信の直前に呼ぶ（送信が成功して画面が移るときに止めないため）
  return {
    allowLeave: () => {
      bypass.current = true
    },
  }
}
