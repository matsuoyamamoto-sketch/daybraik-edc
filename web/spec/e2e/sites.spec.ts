// 施設一覧の入力の形の通しのテスト（DS-04 8 章。2026-12-16）: DM が一覧を入力の形にし、登録中の施設 21 の契約の印を外して確かめると、
// 一括取り込みと同じ確かめの画面に施設番号付きのエラーが出る（画面が送る印は真偽値のまま届く）。「一覧に戻って直す」で戻ると入力が残り
// （Inertia の履歴に覚える）、変えたまま画面を離れようとすると確かめの窓で止まる。保存はしない（ほかのテストの施設を変えない）
import { readFileSync } from "node:fs"
import { expect, test } from "@playwright/test"

type Cookie = { name: string; value: string }
type State = { dm_cookie: Cookie; sites_path: string }

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

test("DM が一覧で印を外して確かめるとエラーが出て、戻ると入力が残り、変えたまま離れると確かめの窓で止まる（URS-SITE-003・004）", async ({
  page,
  context,
  baseURL,
}) => {
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  const domain = new URL(baseURL!).hostname
  await context.clearCookies()
  await context.addCookies([{ ...s.dm_cookie, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])

  await page.goto(s.sites_path)
  const contract = page.getByLabel("21 契約", { exact: true })
  await expect(contract).toHaveCount(0)
  await page.getByRole("button", { name: "印と状態を入れる" }).click()
  await expect(contract).toBeChecked()
  await expect(page.getByRole("button", { name: "確かめる（0 施設）" })).toBeDisabled()
  await contract.uncheck()
  await page.getByRole("button", { name: "確かめる（1 施設）" }).click()

  // 確かめの画面（何も保存しない）。印は真偽値のまま届き、登録中の施設の印は外せないエラーになる
  await expect(page.getByRole("heading", { name: /施設一覧の入力の確認/ })).toBeVisible()
  await expect(page.getByText("施設 21 は登録中・登録終了のため、契約の確認を外せません。")).toBeVisible()
  await expect(page.getByText("エラーがあるか変更がないため、反映できません。一覧に戻って直してください。")).toBeVisible()

  // 戻ると入力が残る
  await page.getByRole("button", { name: "一覧に戻って直す（入力は残ります）" }).click()
  await expect(contract).not.toBeChecked()
  await expect(contract.locator("xpath=ancestor::td")).toHaveAttribute("data-changed", "true")

  // 変えたまま離れようとすると止める
  await page.getByRole("link", { name: "21", exact: true }).click()
  const dialog = page.getByRole("dialog", { name: "保存していない入力があります" })
  await expect(dialog).toBeVisible()
  await dialog.getByRole("button", { name: "この画面に残る" }).click()
  await expect(dialog).toBeHidden()
  await expect(contract).not.toBeChecked()

  // やめると見るだけの形に戻り、止めずに移れる
  await page.getByRole("button", { name: "やめる" }).click()
  await expect(contract).toHaveCount(0)
  await page.getByRole("link", { name: "21", exact: true }).click()
  await expect(page).toHaveURL(/\/sites\/\d+$/)
  expect(errors).toEqual([])
})
