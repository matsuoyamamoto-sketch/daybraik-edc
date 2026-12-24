// 画面の文言。サーバが利用者の言語の config/locales/frontend.*.yml（frontend:）を shared の messages で渡す。
// ログイン・試験の構築・施設などの画面は、サーバの言語ファイルの名前空間（identity・studies・sites など。InertiaPages）も引く。
// 置き換えは Rails と同じ %{name}。count を渡し、値が { one, other }（zero）の形なら Rails と同じく数で選ぶ
import { usePage } from "@inertiajs/react"
import { useCallback } from "react"
import type { Messages } from "@/types"

export type Translate = (key: string, vars?: Record<string, string | number | null | undefined>) => string

export function translate(messages: Messages, key: string, vars?: Record<string, string | number | null | undefined>): string {
  let node: string | Messages | undefined = messages
  for (const part of key.split(".")) {
    if (node === undefined || typeof node === "string") return key
    node = node[part]
  }
  if (node !== undefined && typeof node !== "string" && typeof vars?.count === "number") {
    const n = vars.count
    const form = n === 0 && typeof node.zero === "string" ? "zero" : n === 1 && typeof node.one === "string" ? "one" : "other"
    node = node[form]
  }
  if (typeof node !== "string") return key
  return node.replace(/%\{([a-z0-9_]+)\}/g, (_, name: string) => String(vars?.[name] ?? ""))
}

export function useT(): Translate {
  const { messages } = usePage().props
  return useCallback<Translate>((key, vars) => translate(messages, key, vars), [messages])
}
