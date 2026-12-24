// クエリの操作の送信（QueryPanel・AI の下書きの画面）: サーバが処理の後に戻す先（今の画面の URL）と、戻った画面の flash の alert
import type { Page } from "@inertiajs/core"

export const returnTo = () => `${window.location.pathname}${window.location.search}`
export const alertOf = (page: Page) => (page.flash as { alert?: string } | undefined)?.alert
