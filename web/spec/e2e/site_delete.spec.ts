// 施設の削除の通しのテスト（DS-04 決定 11。2026-12-18）: DM が施設を追加し（準備中・付与なし）、詳細の画面で削除の理由を入れて
// 「この施設を削除する」を押すと確かめの窓が出る。「やめる」なら残り、「削除する」で消えて一覧に戻る（施設番号は次の施設に使える）
import { readFileSync } from "node:fs"
import { expect, test } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = { dm_cookie: Cookie; sites_path: string; institutions: { new_site_path: string } }

test("DM が誤って追加した施設を、詳細の画面で理由を入れ、確かめの窓を経て削除する（URS-SITE-001）", async ({ page, context, baseURL }) => {
  const s = JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  const domain = new URL(baseURL!).hostname
  await context.clearCookies()
  await context.addCookies([{ ...s.dm_cookie, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])

  await page.goto(s.institutions.new_site_path)
  const next = (await page.getByText(/施設番号は自動で付けます（次は [0-9]+）/).textContent())!.match(/次は ([0-9]+)/)![1]
  await page.getByLabel("施設名（日本語）").fill("通しのテスト誤登録病院") // 辞書があってもなくても同じ欄の名前
  await page.getByRole("button", { name: "追加する" }).click()
  await expect(page.getByText(`施設 ${next} を追加しました。`)).toBeVisible()
  expect(new URL(page.url()).pathname).toBe(s.sites_path) // 追加したら施設一覧へ戻る（2026-12-18）
  await page.getByTestId("study-sites").getByRole("link", { name: next, exact: true }).click()

  const box = page.getByTestId("site-delete")
  await box.getByLabel(/削除の理由/).fill("施設を取り違えて追加したため")
  await box.getByRole("button", { name: "この施設を削除する" }).click()
  const dialog = page.getByRole("dialog")
  await expect(dialog).toContainText(`施設 ${next}（通しのテスト誤登録病院）を削除します。元に戻せません。`)
  await dialog.getByRole("button", { name: "やめる" }).click()
  await expect(dialog).toHaveCount(0)
  await expect(page.getByRole("heading", { level: 2 })).toContainText(next) // まだ詳細の画面

  await box.getByRole("button", { name: "この施設を削除する" }).click()
  await page.getByRole("dialog").getByRole("button", { name: "削除する" }).click()
  await expect(page.getByText(`施設 ${next} を削除しました。`)).toBeVisible()
  expect(new URL(page.url()).pathname).toBe(s.sites_path)
  await expect(page.getByText("通しのテスト誤登録病院")).toHaveCount(0)

  await page.goto(s.institutions.new_site_path)
  await expect(page.getByText(`施設番号は自動で付けます（次は ${next}）`, { exact: false })).toBeVisible()
  expect(errors).toEqual([])
})
