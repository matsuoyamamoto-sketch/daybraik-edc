// 前のプログラムのまま動いているブラウザの通しのテスト（2026-12-18。lib/resolvePage.ts）: 画面の移動の応答に、今のプログラムの
// 知らない画面の名前が来たら（作り直しの後の最初の操作がログインの送信で、版の番号だけ新しくなったとき）、止まらずにその画面の
// URL をまるごと 1 回読み直して開く。応答の画面の名前を書き換えて、前のプログラムの知らない画面を作る
import { readFileSync } from "node:fs"
import { expect, test } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = { institutions: { cookie: Cookie; path: string } }

test("画面の移動で知らない画面を受け取ると、その画面をまるごと 1 回読み直して開く", async ({ page, context, baseURL }) => {
  const s = JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  const domain = new URL(baseURL!).hostname
  const { cookie } = s.institutions
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])

  await page.goto("/")
  const visits: string[] = []
  await page.route(`**${s.institutions.path}`, async (route) => {
    const inertia = route.request().headers()["x-inertia"] === "true"
    visits.push(inertia ? "移動" : "読み直し")
    if (!inertia) return route.continue()
    const response = await route.fetch()
    const body = (await response.json()) as { component: string }
    await route.fulfill({ response, json: { ...body, component: "Admin/NewerScreen" } })
  })

  await page.getByRole("link", { name: "医療機関の辞書" }).click()
  await expect(page.getByRole("heading", { name: "医療機関の辞書", level: 2 })).toBeVisible()
  expect(new URL(page.url()).pathname).toBe(s.institutions.path)
  expect(visits).toEqual(["移動", "読み直し"])
  // 読み直した後に画面が引けたので、読み直しの印は消えている（次の作り直しでもまた 1 回読み直せる）
  expect(await page.evaluate(() => sessionStorage.getItem("edc:reloaded-for-page"))).toBeNull()
  expect(errors).toEqual([])
})
