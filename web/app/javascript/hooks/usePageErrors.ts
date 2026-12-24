// 画面の POST をサーバが断ったときの誤りの文（Inertia の props.errors。キーごと）。なければ空
import { usePage } from "@inertiajs/react"

export function usePageErrors() {
  return (usePage().props.errors ?? {}) as Record<string, string>
}
