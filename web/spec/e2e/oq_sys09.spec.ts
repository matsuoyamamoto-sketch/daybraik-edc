// OQ-SYS-09（DS-14 4.4。DS-13 No.9。段階 19 の 19-2）: DS-13 の DDL を当てた後の通しの動きを、架空の試験で画面だけで確かめる。
// 2026-12-19 のユーザーの決定: 範囲は試験の作成から検証済みのアーカイブまで（確定と DB からの削除は lifecycle.spec.ts が確かめる）。
// 準備（edc:e2e:prepare）はアカウントだけを作り、試験・施設・試験の付与は画面で作る。症例は 1 例で一通り。
//   試験の管理者（STUDY_ADMIN）: 試験の作成（準備中。最初の担当者に DM と LEAD_DM）
//   DM: spec の取り込み → LEAD_DM: AI 支援の要素をまとめてレビュー → DM: UAT 展開（準備中 → 実施中）
//   DM: 施設の追加（自動の番号 001）→ 試験の利用者の画面で PI と CRC を付与 → 施設の詳細で確認の印 3 つ → 登録中
//   CRC: 症例の登録 → スクリーニングの 4 フォームを入力完了 → 組み入れ → 割付の Visit を開く
//   PI: 割り付ける → 症例に署名 → DM: 試験全体をロック → 終了の申請 → LEAD_DM: 電子署名で承認 → 定期処理でアーカイブ（検証済み）
// 監査証跡の連鎖は 3 つで確かめる（2026-12-19 のユーザーの選択）: ①アーカイブの独立した検証（verify_archive.py が連鎖も確かめる）で
// 検証済み ②アーカイブの監査証跡（db/audit_events.jsonl）に、試験の作成から終了までの操作が順に並び、連番に抜けがない
// ③毎日の連鎖の検証（edc:jobs:audit_verify）で不一致 0・失敗 0
import { execFileSync, spawnSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext, type Locator, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type Login = { login: string; password: string }
type State = {
  oq_sys09: {
    oid: string
    spec_file: string
    admin_cookie: Cookie
    dm_cookie: Cookie
    lead_cookie: Cookie
    pi_cookie: Cookie
    crc_cookie: Cookie
    dm: { login: string }
    lead: Login
    pi: Login & { email: string }
    crc: { email: string }
  }
}

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State
const ARCHIVE_ROOT = "tmp/e2e/archive"
const RAILS_ENV = { RAILS_ENV: "test", EDC_DB_NAME: "edc_e2e", RAILS_LOG_LEVEL: "warn", EDC_ARCHIVE_ROOT: ARCHIVE_ROOT }

// 定期処理（テストのサーバはジョブを動かさないため）。標準出力を返す
function rails(args: string[]) {
  const r = spawnSync("bin/rails", args, { env: { ...process.env, ...RAILS_ENV }, encoding: "utf8", timeout: 180_000 })
  return { status: r.status, out: `${r.stdout}${r.stderr}` }
}

function runArchiveJobs() {
  execFileSync("bin/rails", ["edc:jobs:archives"], { env: { ...process.env, ...RAILS_ENV }, stdio: ["ignore", "inherit", "inherit"], timeout: 180_000 })
}

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

// 署名のダイアログ: そのセッションで最初の署名はログイン ID も入れる
async function sign(page: Page, who: Login) {
  const dialog = page.getByTestId("sign-dialog")
  await expect(dialog.getByTestId("sign-meaning")).not.toBeEmpty()
  const login = dialog.getByTestId("sign-login")
  if (await login.isVisible()) await login.fill(who.login)
  await dialog.getByTestId("sign-password").fill(who.password)
  await dialog.getByTestId("sign-submit").click()
}

// フォームを入力完了にする（警告があれば確かめの窓で続ける）
async function complete(page: Page) {
  await page.getByTestId("form-complete").click()
  const confirm = page.getByTestId("form-complete-confirm")
  const saved = page.getByText("フォームを保存しました。")
  await expect(saved.or(confirm)).toBeVisible()
  if (await confirm.isVisible()) await confirm.click()
  await expect(saved).toBeVisible()
  await expect(page.getByTestId("form-complete")).toHaveCount(0)
}

async function fillDate(page: Page, testId: string, value: string) {
  await page.getByTestId(testId).fill(value)
  await page.getByTestId(testId).press("Tab")
}

// Mantine の Select: 欄を開いて選択肢を選ぶ（ラベルは選択肢の一覧にも付くため、欄は combobox で探す）
const select = (page: Page, name: string) => page.getByRole("combobox", { name, exact: true })
async function choose(page: Page, field: Locator, option: string | RegExp) {
  await field.click()
  await page.getByRole("option", { name: option }).click()
}

// 1 つの操作が止まったら、テスト全体の時間切れ（10 分）を待たずに落とす
test.use({ actionTimeout: 30_000 })

test("OQ-SYS-09: 試験の作成から UAT 展開・施設・症例の入力・割付・署名・ロック・終了を経て、アーカイブが検証済みになり、監査証跡の連鎖が正しい（URS-REL-003・URS-EXP-007）", async ({
  page,
  context,
  baseURL,
}) => {
  test.setTimeout(600_000) // 画面の操作が多く、定期処理（bin/rails）も動かす
  const s = state().oq_sys09
  const today = new Date().toLocaleDateString("sv-SE", { timeZone: "Asia/Tokyo" }) // 施設の時刻帯の今日（YYYY-MM-DD）
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))

  // 1. 試験の管理者: ホームの「新しい試験」から試験を作る（準備中。UAT 用の施設 T01〜T03 も作る）
  await signIn(context, baseURL!, s.admin_cookie)
  await page.goto("/")
  await page.getByRole("link", { name: "新しい試験" }).click()
  await expect(page.getByTestId("uat-sites")).toContainText("T01〜T03")
  await page.getByLabel("試験 OID").fill(s.oid)
  await page.getByLabel("試験名（日本語）").fill(`OQ-SYS-09 の架空試験 ${s.oid}`)
  await page.getByLabel("DM のログイン ID").fill(s.dm.login)
  await page.getByLabel("LEAD_DM（データマネジメント責任者）のログイン ID").fill(s.lead.login)
  await page.getByLabel("理由（任意）").fill("OQ-SYS-09 の通しの確かめ")
  await page.getByRole("button", { name: "試験を作る" }).click()
  await expect(page.getByText(`試験 ${s.oid} を作りました。`)).toBeVisible()

  // 2. DM: ホームの試験から試験の画面へ（準備中）→ spec の取り込み（ファイルを選ぶ → 差分を確かめて適用 → 改訂 r1）
  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto("/")
  await page.getByTestId("studies").getByRole("link", { name: s.oid }).click()
  await expect(page).toHaveURL(/\/studies\/\d+$/)
  const studyPath = new URL(page.url()).pathname
  const studyStatus = page.locator("tr", { has: page.locator("th", { hasText: /^状態$/ }) })
  await expect(studyStatus).toContainText("準備中")
  await page.goto(`${studyPath}/import`)
  const [chooser] = await Promise.all([page.waitForEvent("filechooser"), page.getByLabel("YAML ファイル").click()])
  await chooser.setFiles(s.spec_file)
  await page.getByLabel("変更理由（5〜1000 文字。監査証跡に残る）").fill("最初の試験定義（OQ-SYS-09）")
  await page.getByRole("button", { name: "差分を確認する" }).click()
  await expect(page.getByRole("heading", { name: `${s.oid} の spec の差分の確認` })).toBeVisible()
  await page.getByTestId("apply").click()
  await expect(page.getByText("改訂 r1 を作りました。")).toBeVisible()
  await expect(page).toHaveURL(new RegExp(`${studyPath}/versions/r1`))
  // AI 支援の要素が未レビューのうちは UAT に展開できない
  await expect(page.getByTestId("deploy-blocked")).toBeVisible()
  await expect(page.getByTestId("deploy-submit")).toBeDisabled()

  // 3. LEAD_DM: 版の詳細の「AI の変更とレビュー」で未レビューをまとめてレビュー済みにする
  // （直前の DM の画面と同じ URL に #elements だけを足すと読み直さないため、版の詳細を開いてからタブを選ぶ）
  await signIn(context, baseURL!, s.lead_cookie)
  await page.goto(`${studyPath}/versions/r1`)
  await page.getByRole("tab", { name: /AI の変更とレビュー/ }).click()
  await page.getByTestId("ai-approve-all").click()
  await page.getByTestId("ai-approve-all-confirm").click()
  await expect(page.getByText("未レビューの要素をまとめてレビュー済みにしました。")).toBeVisible()
  await expect(page.getByTestId("ai-changes-count")).toContainText("未レビュー 0 件")

  // 4. DM: UAT に展開する → 試験は実施中（DS-13 の study.activate）
  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto(`${studyPath}/versions/r1`)
  await expect(page.getByTestId("deploy-blocked")).toHaveCount(0)
  await page.getByLabel("リリースの説明（5〜1000 文字）").fill("最初の UAT 展開（OQ-SYS-09）")
  await page.getByTestId("deploy-submit").click()
  await expect(page.getByText(/UAT 版 .+ を作り、UAT のフォームを付け替えました。/)).toBeVisible()
  await page.goto(studyPath)
  await expect(studyStatus).toContainText("実施中")

  // 5. DM: 施設の追加（施設番号は自動の 001）→ 一覧へ戻る
  await page.goto(`${studyPath}/sites`)
  await page.getByRole("link", { name: "施設の追加" }).click()
  await page.getByLabel("施設名（日本語）").fill("OQ 架空病院")
  await page.getByRole("button", { name: "追加する" }).click()
  await expect(page.getByText("施設 001 を追加しました。")).toBeVisible()

  // 6. DM: 試験の利用者の画面で、準備で作った PI・CRC を施設 001 に付与する（登録済みの人は招待せず付与だけ）
  await page.goto(`${studyPath}/members`)
  for (const [email, role] of [
    [s.pi.email, /^PI（/],
    [s.crc.email, /^CRC（/],
  ] as const) {
    await page.getByLabel("メールアドレス").fill(email)
    await page.getByRole("textbox", { name: "氏名", exact: true }).fill("OQ の担当者")
    await choose(page, select(page, "ロール"), role)
    await choose(page, select(page, "施設"), /^001 /)
    await choose(page, select(page, "本人確認（必須）"), "職員名簿・人事情報")
    await page.getByRole("button", { name: "招待する" }).click()
    await expect(page.getByText(`${email} は登録済みのため、ロールを付与しました。`)).toBeVisible()
  }
  const members = page.getByTestId("members")
  await expect(members.locator("tbody tr").filter({ hasText: s.pi.login })).toContainText("001")
  await expect(members.locator("tbody tr").filter({ hasText: s.crc.email.split("@")[0] })).toContainText("001")

  // 7. DM: 施設の詳細で確認の印 3 つを入れ、状態を登録中にする（責任医師がいる）
  await page.goto(`${studyPath}/sites`)
  await page.getByRole("link", { name: "001", exact: true }).click()
  await expect(page).toHaveURL(/\/sites\/\d+$/)
  for (const label of ["審査委員会の承認", "実施医療機関の長の許可", "契約"]) await page.getByLabel(label, { exact: true }).check()
  await page.getByRole("button", { name: "変更する" }).click()
  await expect(page.getByText("施設を変更しました。")).toBeVisible()
  await choose(page, select(page, "変更後の状態"), "登録中")
  await page.getByRole("button", { name: "状態を変える" }).click()
  await expect(page.getByText("状態を 登録中 にしました。")).toBeVisible()

  // 8. CRC: 症例の登録 → スクリーニングを開き、同意取得・患者背景・適格性確認・ECOG を入力完了にする
  await signIn(context, baseURL!, s.crc_cookie)
  await page.goto(`${studyPath}/subjects`)
  await page.getByRole("button", { name: "症例を登録" }).click()
  await page.getByRole("button", { name: "登録する" }).click()
  await expect(page.getByText(/症例 .+ を登録しました。/)).toBeVisible()
  await expect(page).toHaveURL(/\/subjects\/\d+$/)
  const subjectPath = new URL(page.url()).pathname
  const subjectNo = ((await page.getByText(/症例 .+ を登録しました。/).textContent()) ?? "").replace(/^.*症例 (.+) を登録しました。.*$/, "$1")
  const scr = page.getByTestId("event-SCR")
  await scr.getByRole("button", { name: "Visit を開く" }).click()
  await expect(page.getByText("Visit を開きました。")).toBeVisible()
  await scr.getByRole("link", { name: "同意取得" }).click()
  await fillDate(page, "IC_MAIN.1.DSSTDAT", today)
  await complete(page)
  await page.getByTestId("form-next").click() // 患者背景
  await page.getByTestId("DM_MAIN.1.BRTHDAT").fill("1960-04-01")
  await page.getByRole("radio", { name: "男性" }).check()
  await complete(page)
  await page.getByTestId("form-next").click() // 適格性確認
  await page.getByRole("radio", { name: "はい" }).check()
  await complete(page)
  await page.goto(page.url().replace(/\/forms\/IE$/, "/forms/ECOG"))
  await fillDate(page, "ECOG_MAIN.1.RSDAT", today)
  await page.getByRole("radio", { name: "0: 無症状で社会活動ができる" }).check()
  await complete(page)

  // 組み入れ（適格性の確認日と理由）→ 割付の Visit を開く
  await page.goto(subjectPath)
  await choose(page, page.getByTestId("status-to"), "組み入れ")
  await page.getByLabel("適格性の確認日").fill(today)
  await page.getByLabel("適格性の確認日").press("Enter")
  await page.getByLabel("変更の理由").fill("適格性を確認した（OQ-SYS-09）")
  await page.getByRole("button", { name: "状態を変える" }).click()
  await expect(page.getByText("状態を「組み入れ」にしました。")).toBeVisible()
  await expect(page.getByTestId("subject-status")).toHaveText("組み入れ")
  await page.getByTestId("event-RAND").getByRole("button", { name: "Visit を開く" }).click()
  await expect(page.getByText("Visit を開きました。")).toBeVisible()

  // 9. PI: 割り付ける（確認のダイアログ。群は出ない）→ 症例に署名する（最初の署名はログイン ID とパスワード）
  await signIn(context, baseURL!, s.pi_cookie)
  await page.goto(subjectPath)
  const panel = page.getByTestId("randomization")
  await expect(panel.getByTestId("randomization-checks-all-ok")).toBeVisible()
  await panel.getByTestId("randomize-open").click()
  await page.getByTestId("randomize-submit").click()
  await expect(page.getByText(new RegExp(`${subjectNo}.*割り付けました`))).toBeVisible()
  await expect(panel.getByTestId("randomization-done")).toHaveText("割付済み")
  await expect(page.getByTestId("subject-status")).toHaveText("割付済み")
  const card = page.getByTestId("signature-card")
  await expect(card.getByTestId("signature-status")).toContainText("署名待ち")
  await card.getByTestId("signature-sign").click()
  await expect(page.getByTestId("sign-dialog").getByTestId("sign-targets")).toContainText(subjectNo)
  await sign(page, s.pi)
  await expect(page.getByText("1 件に署名しました。")).toBeVisible()
  await expect(card.getByTestId("signature-status")).toContainText("署名済み")

  // 10. DM: 試験の画面のメニューから試験全体をロックする
  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto(studyPath)
  await page.getByTestId("lock-menu").click()
  await page.getByTestId("lock-apply-lock").click()
  await page.getByTestId("lock-reason").fill("最終解析のためのデータの固定（OQ-SYS-09）")
  await page.getByTestId("lock-submit").click()
  await expect(page.getByText("ロックしました。")).toBeVisible()

  // 11. DM: 終了とアーカイブ（9 つの条件を満たす）→ 終了を申請する
  await page.getByRole("navigation").getByRole("link", { name: "終了とアーカイブ", exact: true }).click()
  await expect(page.getByTestId("lifecycle-state")).toHaveText("実施中")
  await expect(page.locator('[data-testid^="precondition-"][data-ok="true"]')).toHaveCount(9)
  await page.getByTestId("lifecycle-reason").fill("最終解析のデータを固定したため（OQ-SYS-09）")
  await page.getByTestId("lifecycle-request").click()
  await page.getByTestId("lifecycle-request-submit").click()
  await expect(page.getByText("申請しました。承認できる人にメールで知らせました。")).toBeVisible()
  const lifecyclePath = new URL(page.url()).pathname

  // 12. LEAD_DM: 電子署名で承認 → 終了・アーカイブの作成待ち → 定期処理でアーカイブを作り、独立した検証を経て検証済み
  await signIn(context, baseURL!, s.lead_cookie)
  await page.goto(lifecyclePath)
  await page.getByTestId("lifecycle-approve").click()
  await expect(page.getByTestId("sign-meaning")).toContainText("試験を終了し、アーカイブを作る")
  await sign(page, s.lead)
  await expect(page.getByText("試験を終了しました。アーカイブの作成を依頼しました。")).toBeVisible()
  await expect(page.getByTestId("lifecycle-state")).toHaveText("終了")
  await expect(page.getByTestId("lifecycle-archive-status")).toHaveText("作成待ち")
  runArchiveJobs()
  await expect(page.getByTestId("lifecycle-archive-status")).toHaveText("検証済み", { timeout: 15_000 })
  const archive = page.getByTestId("lifecycle-archive")
  await expect(archive).toContainText("verify_archive.py 1.1")
  const location = (await archive.locator("code").nth(1).textContent()) ?? ""
  expect(location).toMatch(new RegExp(`^archive/${s.oid}/arc_[0-9A-Z]{26}$`))
  const dir = `${ARCHIVE_ROOT}/${location}`
  const manifest = JSON.parse(readFileSync(`${dir}/manifest.json`, "utf8")) as { format: string; files: { name: string }[] }
  expect(manifest.format).toBe("edc-archive/1")
  expect(manifest.files.map((f) => f.name)).toEqual(
    expect.arrayContaining(["tools/verify_archive.py", "audit/audit_chain.tsv", "db/audit_events.jsonl", "casebooks/001.zip"]),
  )

  // 監査証跡の連鎖: アーカイブの監査証跡に、試験の作成から終了までの操作が順に並び、連番に抜けがない
  // （操作した人のログイン ID も見る。行は連番の順）
  const events = readFileSync(`${dir}/db/audit_events.jsonl`, "utf8")
    .trim()
    .split("\n")
    .map((line) => JSON.parse(line) as { seq: number; action: string; actor_login: string; target_ref: string | null })
  expect(events.map((e) => e.seq)).toEqual(events.map((_, i) => i + 1))
  const who = { admin: "e2e.oqadmin.", dm: s.dm.login, lead: s.lead.login, pi: s.pi.login, crc: s.crc.email.split("@")[0] }
  const steps: [string, keyof typeof who][] = [
    ["study.create", "admin"],
    ["role_assignment.grant", "admin"], // 最初の担当者 DM・LEAD_DM
    ["role_assignment.grant", "admin"],
    ["spec_version.create", "dm"],
    ["spec_review.record", "lead"],
    ["study.activate", "dm"], // UAT 展開で準備中 → 実施中（DS-13）
    ["release.deploy_uat", "dm"],
    ["study_site.add", "dm"],
    ["role_assignment.grant", "dm"], // PI・CRC
    ["role_assignment.grant", "dm"],
    ["study_site.update", "dm"],
    ["study_site.status_change", "dm"],
    ["subject.register", "crc"],
    ["form_instance.complete", "crc"],
    ["form_instance.complete", "crc"],
    ["form_instance.complete", "crc"],
    ["form_instance.complete", "crc"],
    ["subject.status_change", "crc"],
    ["subject.randomize", "pi"],
    ["signature.sign", "pi"],
    ["data.lock", "dm"],
    ["study.lifecycle_request", "dm"],
    ["study.close", "lead"],
  ]
  let at = 0
  const found = steps.map(([action, actor]) => {
    const i = events.findIndex((e, n) => n >= at && e.action === action)
    at = i + 1
    return i < 0 ? `${action}: なし` : `${action}: ${events[i].actor_login.startsWith(who[actor]) ? actor : events[i].actor_login}`
  })
  expect(found).toEqual(steps.map(([action, actor]) => `${action}: ${actor}`))
  expect(events[0].action).toBe("study.create")
  expect(events[events.length - 1].action).toBe("study.close")

  // 毎日の連鎖の検証: 不一致 0・失敗 0
  const verified = rails(["edc:jobs:audit_verify"])
  expect(verified.status).toBe(0)
  expect(verified.out).toMatch(/不一致 0・失敗 0/)
  expect(errors).toEqual([])
})
