// 運用の確認の部品: 2 つの環境・人・届いたメール・確認コード・管理タスク。続きから流せるよう ~/edc-ops/state.json に残す
import { spawnSync } from "node:child_process"
import { createHmac } from "node:crypto"
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs"
import { homedir } from "node:os"
import { expect, type Browser, type Locator, type Page } from "@playwright/test"

export type Env = "uat" | "prod"
export type Role = "admin" | "dm" | "lead" | "pi" | "crc"
export const OPS = process.env.EDC_OPS_DIR ?? `${homedir()}/edc-ops`
export const URLS: Record<Env, string> = { uat: "https://uat.localhost:3200", prod: "https://prod.localhost:3201" }
export const OID = "OPS-001"
export const PASSWORD = "Ops-Check.2026!x"
export const email = (who: Role) => `ops.${who}@example.org`
export const today = new Date().toLocaleDateString("sv-SE", { timeZone: "Asia/Tokyo" })

type Saved = { secrets: Record<string, string>; steps: Record<string, number>; [key: string]: unknown }
const FILE = `${OPS}/state.json`
export const load = (): Saved => (existsSync(FILE) ? (JSON.parse(readFileSync(FILE, "utf8")) as Saved) : { secrets: {}, steps: {} })
export function save(change: (s: Saved) => void) {
  const s = load()
  change(s)
  writeFileSync(FILE, JSON.stringify(s, null, 1), { mode: 0o600 })
}

// 管理タスク（AWS のスケジューラの代わり）。失敗なら出力を見せて落とす
export function ops(env: Env, args: string[], extra: Record<string, string> = {}): string {
  const r = spawnSync("bash", ["../devenv/opscheck/rails.sh", env, ...args], { env: { ...process.env, ...extra }, encoding: "utf8", timeout: 300_000 })
  expect(r.status, `${env} ${args.join(" ")}\n${r.stdout}${r.stderr}`).toBe(0)
  return r.stdout
}

// 控えと復元・プログラムの強制終了
export function sh(command: string): string {
  const r = spawnSync("bash", ["-c", command], { encoding: "utf8", timeout: 300_000 })
  expect(r.status, `${command}\n${r.stdout}${r.stderr}`).toBe(0)
  return r.stdout
}
export const restore = (what: "backup" | "restore" | "start") => sh(`bash '${OPS}/app/devenv/opscheck/restore.sh' ${what}`)

// 届いたメール（宛先・環境・本文の条件で探す。新しいものから）
function mails(env: Env, to: string): string[] {
  const dir = `${OPS}/mails`
  return readdirSync(dir)
    .sort()
    .reverse()
    .map((f) => readFileSync(`${dir}/${f}`, "latin1"))
    .filter((m) => m.includes(`To: ${to}`) && m.includes(`edc-${env}@example.org`))
    .map((m) => {
      const at = m.indexOf("\r\n\r\n")
      const [head, body] = [m.slice(0, at), m.slice(at + 4)]
      if (/Content-Transfer-Encoding: base64/i.test(head)) return Buffer.from(body, "base64").toString("utf8")
      const plain = /quoted-printable/i.test(head)
        ? body.replace(/=\r\n/g, "").replace(/=([0-9A-F]{2})/g, (_, h: string) => String.fromCharCode(parseInt(h, 16)))
        : body
      return Buffer.from(plain, "latin1").toString("utf8")
    })
}
export async function mail(env: Env, to: string, pattern: RegExp): Promise<string> {
  let found: string | undefined
  await expect.poll(() => (found = mails(env, to).find((m) => pattern.test(m))) !== undefined, { timeout: 60_000, message: `${env} ${to} へのメール ${pattern}` }).toBe(true)
  return found!
}

// 認証アプリの代わり（RFC 6238）。使ったコードは二度使えないので、次の 30 秒を待つ
const step = () => Math.floor(Date.now() / 30_000)
export async function otp(env: Env, who: Role): Promise<string> {
  const id = `${env}/${who}`
  const s = load()
  while (step() <= (s.steps[id] ?? 0)) await new Promise((r) => setTimeout(r, 1000))
  const now = step()
  save((x) => (x.steps[id] = now))
  let bits = ""
  for (const c of s.secrets[id].replace(/\s/g, "")) bits += "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".indexOf(c).toString(2).padStart(5, "0")
  const key = Buffer.from(bits.match(/.{8}/g)!.map((b) => parseInt(b, 2)))
  const counter = Buffer.alloc(8)
  counter.writeBigUInt64BE(BigInt(now))
  const h = createHmac("sha1", key).update(counter).digest()
  return String((h.readUInt32BE(h[19] & 15) & 0x7fffffff) % 1_000_000).padStart(6, "0")
}

// その人のブラウザを開く（ログインの Cookie は人ごとに残す）。画面の JavaScript の誤りは errors に集める
export const errors: string[] = []
export async function open(browser: Browser, env: Env, who: Role): Promise<Page> {
  mkdirSync(`${OPS}/sessions`, { recursive: true })
  const state = `${OPS}/sessions/${env}_${who}.json`
  const context = await browser.newContext({
    baseURL: URLS[env], ignoreHTTPSErrors: true, locale: "ja-JP", timezoneId: "Asia/Tokyo", storageState: existsSync(state) ? state : undefined,
  })
  const page = await context.newPage()
  page.on("pageerror", (e) => errors.push(`${env}/${who}: ${e.message}`))
  return page
}
export async function close(page: Page, env: Env, who: Role) {
  await page.context().storageState({ path: `${OPS}/sessions/${env}_${who}.json` })
  await page.context().close()
}
export async function as(browser: Browser, env: Env, who: Role, work: (page: Page) => Promise<void>) {
  const page = await open(browser, env, who)
  await work(page)
  await close(page, env, who)
}

// 招待のメールのリンクから、パスワード → 多要素認証 → 復旧コードでアカウントを有効にする
export async function activate(browser: Browser, env: Env, who: Role) {
  const link = (await mail(env, email(who), /\/invitation\?/)).match(/https:\/\/\S+\/invitation\?\S+/)![0]
  expect(link.startsWith(URLS[env])).toBe(true)
  await as(browser, env, who, async (page) => {
    await page.goto(link)
    await page.getByLabel(/^新しいパスワード( \*)?$/).fill(PASSWORD)
    await page.getByLabel("新しいパスワード（確認）").fill(PASSWORD)
    await page.getByRole("button", { name: "次へ" }).click()
    const secret = (await page.getByTestId("totp-secret").textContent())!
    save((s) => (s.secrets[`${env}/${who}`] = secret))
    await page.getByLabel("確認コード").fill(await otp(env, who))
    await page.getByRole("button", { name: "登録する" }).click()
    await expect(page.getByTestId("recovery-codes")).toBeVisible()
    await page.getByRole("link", { name: "書き写したので次へ進む" }).or(page.getByRole("button", { name: "書き写したので次へ進む" })).click()
    await expect(page.getByRole("button", { name: "ログアウト" }).or(page.getByRole("heading", { name: "試験の一覧" })).first()).toBeVisible()
  })
}
export async function login(page: Page, env: Env, who: Role) {
  await page.context().clearCookies()
  await page.goto("/login")
  await page.getByLabel("ログイン ID").fill(email(who))
  await page.getByLabel(/^パスワード( \*)?$/).fill(PASSWORD)
  await page.getByRole("button", { name: "ログイン" }).click()
  await page.getByLabel("確認コード").fill(await otp(env, who))
  await page.getByRole("button", { name: "確認" }).click()
  await expect(page).not.toHaveURL(/login/)
}

// 開いて読める架空のプロトコル（ブラウザで PDF にする）。手で見て回る人も開くため、中身のない PDF にしない
export async function protocolPdf(browser: Browser, version: string): Promise<Buffer> {
  const page = await browser.newPage()
  await page.setContent(`<html lang="ja"><body style="font-family:sans-serif;line-height:1.8">
    <h1>架空の治験実施計画書 ${OID}</h1><p>第 ${version} 版</p><p>運用の確認のための見本です。実在の試験・薬剤・施設とは関係ありません。</p>
    <h2 style="break-before:page">1. 目的</h2><p>架空の薬 A と標準治療を比べる。</p><h2>2. 対象</h2><p>18 歳以上で、本人の同意を得た架空の患者。</p>
    <h2>3. 割付</h2><p>1:1 の割合で 2 群に割り付ける。</p></body></html>`)
  const pdf = await page.pdf({ format: "A4", margin: { top: "20mm", bottom: "20mm", left: "20mm", right: "20mm" } })
  await page.close()
  return pdf
}

export const select = (page: Page, name: string) => page.getByRole("combobox", { name, exact: true })
export async function choose(page: Page, field: Locator, option: string | RegExp) {
  await field.click()
  await page.getByRole("option", { name: option }).click()
}
export async function sign(page: Page, who: Role) {
  const dialog = page.getByTestId("sign-dialog")
  await expect(dialog.getByTestId("sign-meaning")).not.toBeEmpty()
  const id = dialog.getByTestId("sign-login")
  if (await id.isVisible()) await id.fill(email(who))
  await dialog.getByTestId("sign-password").fill(PASSWORD)
  await dialog.getByTestId("sign-submit").click()
}
export async function complete(page: Page) {
  await page.getByTestId("form-complete").click()
  const confirm = page.getByTestId("form-complete-confirm")
  const saved = page.getByText("フォームを保存しました。")
  await expect(saved.or(confirm)).toBeVisible()
  if (await confirm.isVisible()) await confirm.click()
  await expect(saved).toBeVisible()
  await expect(page.getByTestId("form-complete")).toHaveCount(0)
}
export async function fillDate(page: Page, testId: string, value: string) {
  await page.getByTestId(testId).fill(value)
  await page.getByTestId(testId).press("Tab")
}
