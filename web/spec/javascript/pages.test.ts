/// <reference types="vite/client" />
// 画面の一覧（pages/index.ts）の漏れの確かめ: コントローラが render inertia: で返す画面の名前は、すべて一覧にある。
// 一覧にない画面は、ブラウザで「画面 … がありません」となり何も出ない（段階 12 の通しのテストで見つかった）。
// コントローラのソースは vitest（Vite）の import.meta.glob で文字列として読む
import { describe, expect, it } from "vitest"
import { pages } from "@/pages"

const controllers = import.meta.glob<string>("/app/controllers/**/*.rb", { query: "?raw", import: "default", eager: true })

describe("画面の一覧", () => {
  it("コントローラの返す画面はすべて pages/index.ts にある", () => {
    const names = new Set<string>()
    for (const source of Object.values(controllers)) {
      for (const m of source.matchAll(/inertia:\s*"([A-Za-z/]+)"/g)) names.add(m[1])
    }
    expect(Object.keys(controllers).length).toBeGreaterThan(30)
    expect(names.size).toBeGreaterThan(50)
    expect([...names].filter((name) => !(name in pages)).sort()).toEqual([])
  })
})
