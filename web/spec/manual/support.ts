// 操作マニュアルの画像を撮るスクリプトに共通の部品（ログイン・確認コード・撮影・定期処理）
import { execFileSync } from "node:child_process"
import { createHmac } from "node:crypto"
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs"
import { expect, type Browser, type Locator, type Page } from "@playwright/test"
import { UAT } from "./servers"

export type Person = { login: string; password: string; secret: string }

// 準備の処理（edc:manual:prepare・edc:manual:prepare_production）が書いた値
export const readState = <T>(name = "state"): T => JSON.parse(readFileSync(`tmp/manual/${name}.json`, "utf8")) as T

// RFC 6238 の TOTP（SHA-1・30 秒・6 桁。認証アプリと同じ）
export function totp(secret: string, now = Date.now()): string {
  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
  const bits = [...secret.replace(/[=\s]/g, "").toUpperCase()].map((c) => alphabet.indexOf(c).toString(2).padStart(5, "0")).join("")
  const key = Buffer.from((bits.match(/.{8}/g) ?? []).map((b) => parseInt(b, 2)))
  const counter = Buffer.alloc(8)
  counter.writeBigUInt64BE(BigInt(Math.floor(now / 30_000)))
  const mac = createHmac("sha1", key).update(counter).digest()
  return ((mac.readUInt32BE(mac[mac.length - 1] & 0xf) & 0x7fffffff) % 1_000_000).toString().padStart(6, "0")
}

// 同じ確認コードは 2 回使えないため、同じ人の続けてのログインでは次のコードに変わるまで待つ。使ったコードは、別のファイルの撮影からも
// 分かるようにファイルに書く（鍵は準備のたびに変わるので、前の回のものが残っていてもよい）
const USED = "tmp/manual/used_codes.json"
export async function freshCode(page: Page, who: Person): Promise<string> {
  const used = (existsSync(USED) ? JSON.parse(readFileSync(USED, "utf8")) : {}) as Record<string, string>
  while (used[who.secret] === totp(who.secret)) await page.waitForTimeout(1000)
  const code = totp(who.secret)
  writeFileSync(USED, JSON.stringify({ [who.secret]: code, ...Object.fromEntries(Object.entries(used).filter(([k]) => k !== who.secret)) }), { mode: 0o600 })
  return code
}

// 画面（又はその一部）を撮る関数を作る。動き（窓の開閉など）が止まってから、点滅するカーソルを消して撮る
export function shooter(folder: string) {
  const out = `../manual/images/${folder}`
  mkdirSync(out, { recursive: true })
  return async (page: Page, name: string, part?: Locator) => {
    await page.evaluate(() => document.fonts.ready.then(() => undefined))
    await page.waitForTimeout(400)
    await (part ?? page).screenshot({ path: `${out}/${name}.png`, animations: "disabled", caret: "hide" })
  }
}

export async function login(browser: Browser, who: Person, baseURL?: string): Promise<Page> {
  const page = await (await browser.newContext(baseURL ? { baseURL } : {})).newPage()
  await page.goto("/login")
  await page.getByRole("textbox", { name: "ログイン ID" }).fill(who.login)
  await page.getByRole("textbox", { name: "パスワード", exact: true }).fill(who.password)
  await page.getByRole("button", { name: "ログイン", exact: true }).click()
  await page.getByRole("textbox", { name: "確認コード" }).fill(await freshCode(page, who))
  await page.getByRole("button", { name: "確認", exact: true }).click()
  await expect(page.getByRole("heading", { name: "試験の一覧" })).toBeVisible()
  return page
}

// 同じ人は 1 か所でしかログインできず、ログインの回数にも制限がある（1 分に 10 回）ので、ログインした画面を使い回す。ほかのファイルの撮影にも
// ログインの状態（Cookie）を渡す（準備のたびに消す。global-setup.ts）
export const SESSIONS = "tmp/manual/sessions"
export function sessions() {
  const pages = new Map<string, Page>()
  return async (browser: Browser, who: Person, baseURL?: string): Promise<Page> => {
    const file = `${SESSIONS}/${who.login}_${baseURL ? new URL(baseURL).port : "uat"}.json`
    const opened = pages.get(file)
    if (opened) return opened
    let page: Page
    if (existsSync(file)) {
      page = await (await browser.newContext({ storageState: file, ...(baseURL ? { baseURL } : {}) })).newPage()
      await page.goto("/")
      await expect(page.getByRole("heading", { name: "試験の一覧" })).toBeVisible()
    } else {
      page = await login(browser, who, baseURL)
      mkdirSync(SESSIONS, { recursive: true, mode: 0o700 })
      await page.context().storageState({ path: file })
    }
    pages.set(file, page)
    return page
  }
}

// 管理タスクを流す。撮影の中では、本番ではスケジューラやワーカーが流す処理に使う（テストのサーバはジョブを動かさない）
export function rails(args: string[], server = UAT) {
  execFileSync("bin/rails", args, { env: { ...process.env, ...server.env }, stdio: ["ignore", "ignore", "inherit"], timeout: 300_000 })
}

// 電子署名の窓に入れて署名する（ログイン ID は、そのログインで最初の署名だけ）
export async function sign(page: Page, who: Person, before?: () => Promise<void>) {
  const dialog = page.getByTestId("sign-dialog")
  await expect(dialog.getByTestId("sign-meaning")).not.toBeEmpty()
  const field = dialog.getByTestId("sign-login")
  if (await field.isVisible()) await field.fill(who.login)
  await dialog.getByTestId("sign-password").fill(who.password)
  await before?.()
  await dialog.getByTestId("sign-submit").click()
}
