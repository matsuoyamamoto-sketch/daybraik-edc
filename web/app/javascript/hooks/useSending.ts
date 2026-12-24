// 送信中の印と Inertia の送信の組（画面の送信で同じ形）。post は router.post と同じ引数で、送り始め（onStart）で印を立て、
// 終わり（onFinish。成功・失敗・取り消し）で下ろし、渡した onStart・onFinish はその後に呼ぶ。
// 印は fetch など router を使わない処理でも使えるよう setSending も返す
import { router } from "@inertiajs/react"
import { useState } from "react"

type Data = Parameters<typeof router.post>[1]
type Options = NonNullable<Parameters<typeof router.post>[2]>

export function useSending() {
  const [sending, setSending] = useState(false)
  const post = (url: string, data: Data, options: Options = {}) =>
    router.post(url, data, {
      ...options,
      onStart: (visit) => {
        setSending(true)
        options.onStart?.(visit)
      },
      onFinish: (visit) => {
        setSending(false)
        options.onFinish?.(visit)
      },
    })
  return { sending, setSending, post }
}
