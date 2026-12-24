// 送信の後の画面の作り直し。失敗（サーバの flash の alert）のときだけ入力を残し、成功のときは新しい値（lock_version など）で作り直す
import type { Page } from "@inertiajs/core"

export const keepInputOnFailure = (page: Page): boolean => Boolean((page.flash as { alert?: string } | undefined)?.alert)
