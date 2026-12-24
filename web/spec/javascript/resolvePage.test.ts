// 画面の名前から画面の部品を引く（lib/resolvePage.ts）: 知らない画面は、その画面の URL をまるごと 1 回だけ読み直す
// （前のプログラムのまま動いているブラウザ。2026-12-18）。読み直しても知らなければ誤りにし、繰り返さない
import { describe, expect, it, vi } from "vitest"
import { makeResolvePage, RELOADED_KEY, type ResolveEnv } from "@/lib/resolvePage"

const Known = () => null

function setup({ storage = true }: { storage?: boolean } = {}) {
  const values = new Map<string, string>()
  const store = {
    getItem: (k: string) => values.get(k) ?? null,
    setItem: (k: string, v: string) => void values.set(k, v),
    removeItem: (k: string) => void values.delete(k),
  }
  const load = vi.fn()
  const env: ResolveEnv = { storage: () => (storage ? store : null), load }
  return { resolve: makeResolvePage({ "Home/Index": Known }, env), values, load }
}

describe("画面の名前から画面の部品を引く", () => {
  it("知っている画面はその部品を返し、読み直しの印を消す", () => {
    const { resolve, values, load } = setup()
    values.set(RELOADED_KEY, "Admin/Institutions")
    expect(resolve("Home/Index", { url: "/" })).toBe(Known)
    expect(values.has(RELOADED_KEY)).toBe(false)
    expect(load).not.toHaveBeenCalled()
  })

  it("知らない画面は、その画面の URL をまるごと読み直し、読み直すまで今の画面のまま（誤りにしない）", async () => {
    const { resolve, values, load } = setup()
    const result = resolve("Admin/Institutions", { url: "/admin/institutions?tab=1" })
    expect(load).toHaveBeenCalledWith("/admin/institutions?tab=1")
    expect(values.get(RELOADED_KEY)).toBe("Admin/Institutions")
    expect(result).toBeInstanceOf(Promise)
    const settled = await Promise.race([result, new Promise((r) => setTimeout(() => r("pending"), 20))])
    expect(settled).toBe("pending")
  })

  it("読み直しても知らない画面は誤りにし、もう読み直さない（画面の一覧の漏れ）", () => {
    const { resolve, values, load } = setup()
    values.set(RELOADED_KEY, "Admin/Institutions")
    expect(() => resolve("Admin/Institutions", { url: "/admin/institutions" })).toThrow("画面 Admin/Institutions がありません")
    expect(load).not.toHaveBeenCalled()
  })

  it("別の知らない画面は、前に読み直した画面があっても 1 回読み直す", () => {
    const { resolve, values, load } = setup()
    values.set(RELOADED_KEY, "Admin/Institutions")
    void resolve("Kri/Index", { url: "/studies/1/kri" })
    expect(load).toHaveBeenCalledWith("/studies/1/kri")
    expect(values.get(RELOADED_KEY)).toBe("Kri/Index")
  })

  it("読み直した後に画面が引ければ、次にまた作り直したときも 1 回読み直せる", () => {
    const { resolve, load } = setup()
    void resolve("Admin/Institutions", { url: "/admin/institutions" })
    resolve("Home/Index", { url: "/" })
    void resolve("Admin/Institutions", { url: "/admin/institutions" })
    expect(load).toHaveBeenCalledTimes(2)
  })

  it("タブの記録（sessionStorage）が使えないときと、行き先の分からないときは、読み直さずに誤りにする", () => {
    const noStore = setup({ storage: false })
    expect(() => noStore.resolve("Admin/Institutions", { url: "/admin/institutions" })).toThrow("画面 Admin/Institutions がありません")
    expect(noStore.load).not.toHaveBeenCalled()
    const noPage = setup()
    expect(() => noPage.resolve("Admin/Institutions")).toThrow("画面 Admin/Institutions がありません")
    expect(noPage.load).not.toHaveBeenCalled()
  })
})
