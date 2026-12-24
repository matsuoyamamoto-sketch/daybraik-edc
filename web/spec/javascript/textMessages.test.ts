/// <reference types="vite/client" />
// テスト用の区切りと括弧の言葉（textMessages.ts）が、画面の言葉のファイル（frontend.ja.yml・frontend.en.yml の common）と
// 同じこと。英語は ", " と半角の括弧（2026-12-21 のユーザーの決定）。言葉のファイルは vitest（Vite）の import.meta.glob で読む
import { describe, expect, it } from "vitest"
import { TEXT_EN, TEXT_JA } from "./textMessages"

const files = import.meta.glob<string>("/config/locales/frontend.*.yml", { query: "?raw", import: "default", eager: true })

// common: の下の「キー: "値"」の行を読む（値は引用符の中だけ）
function commonText(lang: string): Record<string, string> {
  const lines = files[`/config/locales/frontend.${lang}.yml`].split("\n")
  const start = lines.findIndex((l) => l === "    common:")
  const out: Record<string, string> = {}
  for (const line of lines.slice(start + 1)) {
    if (!line.startsWith("      ")) break
    const m = line.match(/^ {6}([a-z_]+): "([^"]*)"/)
    if (m) out[m[1]] = m[2]
  }
  return out
}

describe("区切りと括弧の言葉", () => {
  it("テスト用の言葉は言葉のファイルと同じ", () => {
    for (const [lang, text] of [
      ["ja", TEXT_JA],
      ["en", TEXT_EN],
    ] as const) {
      const file = commonText(lang)
      for (const [key, value] of Object.entries(text.common)) expect([lang, key, file[key]]).toEqual([lang, key, value])
    }
  })
})
