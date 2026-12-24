// 画面からの JSON の要求（lib/http.ts）: CSRF のトークンは、inertia_rails が書き直す Cookie（XSRF-TOKEN）を <meta> より先に使う。
// 画面からログインするとトークンが変わり、最初に読んだページの <meta> は古いまま（それを送ると 422 になっていた）
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"
import { csrfToken, postJson } from "@/lib/http"

const setCookie = (value: string) => {
  document.cookie = `XSRF-TOKEN=${value}; path=/`
}

describe("CSRF のトークン", () => {
  beforeEach(() => {
    const meta = document.createElement("meta")
    meta.name = "csrf-token"
    meta.content = "meta-token-before-login"
    document.head.appendChild(meta)
  })
  afterEach(() => {
    document.head.querySelectorAll('meta[name="csrf-token"]').forEach((m) => m.remove())
    document.cookie = "XSRF-TOKEN=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT"
    vi.unstubAllGlobals()
  })

  it("Cookie があれば Cookie の値（URL の符号を戻す）、なければ <meta> の値", () => {
    expect(csrfToken()).toBe("meta-token-before-login")
    setCookie(encodeURIComponent("new+token/after=login"))
    expect(csrfToken()).toBe("new+token/after=login")
  })

  it("postJson は今のトークンを X-CSRF-Token で送る", async () => {
    setCookie("fresh-token")
    const fetchMock = vi.fn().mockResolvedValue({ ok: true, status: 200, json: () => Promise.resolve({ warnings: [] }) })
    vi.stubGlobal("fetch", fetchMock)
    await postJson("/studies/1/queries/check_text", { text: "値をご確認ください。" })
    const [, init] = fetchMock.mock.calls[0] as [string, RequestInit]
    expect((init.headers as Record<string, string>)["X-CSRF-Token"]).toBe("fresh-token")
  })
})
