// 試験の終了と再開の通しのテスト（DS-13 6 章。段階 16 の 16-1。2026-12-18 のユーザーの決定）: 試験全体のロックがかかった試験 E2L で、
// DM がサイドバーの「終了とアーカイブ」（フリーズとロックの下）から理由を付けて終了を申請し、LEAD_DM が電子署名で承認する。
// 終了した試験は試験の画面の上に帯が出て（ボタンは隠さない）、施設の追加は「試験は終了しています」で断られる。続けて再開も。
// 16-2: 承認の後に定期処理（edc:jobs:archives。テストのサーバはジョブを動かさないため）がアーカイブを作る。検証ツールが動かないと
// 3 回で失敗になり、DM が「作り直す」から新しい番号で作り直すと、盲検の部分・非盲検の部分・独立した検証を経て検証済みになる
// 16-4: 別の試験 E2P で、検証済みのアーカイブの確定を DM が申請し LEAD_DM が署名して承認 → 前提（保持期限の記録・連鎖の検証・署名の検証・
// 外部保管）がそろう前の管理タスクは止まる → 定期処理の後に管理タスク（edc:archives:purge）がアーカイブと照合して DB から削除する
// 16-5: 続けて全体の「アーカイブ」の画面で、アーカイブの管理者がファイルごとにダウンロードし（非盲検には印）、保存期間の延長を申請 →
// 承認者が署名して承認 → 保持期限を延ばし直す。満了日を昨日にした後（テスト専用のタスク）は満了前の通知が出て、廃棄を申請 → 承認 →
// 定期処理がアーカイブと監査証跡の外部保管を消して廃棄済みになる
import { execFileSync, spawnSync } from "node:child_process"
import { existsSync, readFileSync } from "node:fs"
import { expect, test, type BrowserContext, type Page } from "@playwright/test"

type Cookie = { name: string; value: string }
type Login = { login: string; password: string }
type State = {
  lifecycle: { study_path: string; lifecycle_path: string; sites_path: string; dm_cookie: Cookie; lead_cookie: Cookie; dm: Login; lead: Login }
  purge: {
    study_id: number
    oid: string
    lifecycle_path: string
    dm_cookie: Cookie
    lead_cookie: Cookie
    dm: Login
    lead: Login
    archives_path: string
    mgr_cookie: Cookie
    apr_cookie: Cookie
    mgr: Login
    apr: Login
  }
}

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State
const ARCHIVE_ROOT = "tmp/e2e/archive"

const RAILS_ENV = { RAILS_ENV: "test", EDC_DB_NAME: "edc_e2e", RAILS_LOG_LEVEL: "warn", EDC_ARCHIVE_ROOT: ARCHIVE_ROOT }

function runArchiveJobs(env: Record<string, string> = {}) {
  execFileSync("bin/rails", ["edc:jobs:archives"], {
    env: { ...process.env, ...RAILS_ENV, ...env },
    stdio: ["ignore", "inherit", "inherit"],
    timeout: 180_000,
  })
}

// 定期処理・管理タスク（テストのサーバはジョブを動かさないため）。終了コードと標準出力を返す
function rails(args: string[]) {
  const r = spawnSync("bin/rails", args, { env: { ...process.env, ...RAILS_ENV }, encoding: "utf8", timeout: 180_000 })
  return { status: r.status, out: `${r.stdout}${r.stderr}` }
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

async function request(page: Page, reason: string) {
  await page.getByTestId("lifecycle-reason").fill(reason)
  await expect(page.getByTestId("lifecycle-request")).toBeEnabled()
  await page.getByTestId("lifecycle-request").click()
  await page.getByTestId("lifecycle-request-submit").click()
  await expect(page.getByText("申請しました。承認できる人にメールで知らせました。")).toBeVisible()
}

test("DM が終了を申請し LEAD_DM が署名して承認すると、試験は終了して帯が出る。再開も同じ手続き（DS-13 6 章）", async ({ page, context, baseURL }) => {
  test.setTimeout(240_000) // 定期処理（bin/rails）を何度も動かす
  const l = state().lifecycle
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))

  // DM: サイドバーのフリーズとロックの下から開き、9 つの条件を満たしていることを見て、理由を入れて申請する（署名なし）
  await signIn(context, baseURL!, l.dm_cookie)
  await page.goto(l.study_path)
  const nav = page.getByRole("navigation")
  const labels = await nav.getByRole("link").allTextContents()
  expect(labels.indexOf("終了とアーカイブ")).toBeGreaterThan(labels.indexOf("フリーズとロック"))
  await nav.getByRole("link", { name: "終了とアーカイブ", exact: true }).click()
  await expect(page).toHaveURL(new RegExp(`${l.lifecycle_path}$`))
  await expect(page.getByRole("heading", { name: "終了とアーカイブ", exact: true })).toBeVisible()
  await expect(page.getByTestId("lifecycle-state")).toHaveText("実施中")
  await expect(page.getByTestId("lifecycle-preconditions-ok")).toBeVisible()
  await expect(page.locator('[data-testid^="precondition-"][data-ok="true"]')).toHaveCount(9)
  await request(page, "最終解析のデータを固定したため（通しのテスト）")
  await expect(page.getByTestId("lifecycle-waiting")).toContainText("自分の申請")
  await expect(page.getByTestId("lifecycle-withdraw")).toBeVisible()

  // LEAD_DM: 署名のダイアログ（意味の文・保存期間と満了日・申請の理由）で承認 → 終了・アーカイブの作成待ち・帯
  await signIn(context, baseURL!, l.lead_cookie)
  await page.goto(l.lifecycle_path)
  await expect(page.getByTestId("lifecycle-current-entry")).toContainText("最終解析のデータを固定したため")
  await page.getByTestId("lifecycle-approve").click()
  await expect(page.getByTestId("sign-meaning")).toContainText("試験を終了し、アーカイブを作る")
  await expect(page.getByTestId("sign-targets")).toContainText("保存期間 15 年")
  await expect(page.getByTestId("lifecycle-sign-text")).toContainText("最終解析のデータを固定したため")
  await sign(page, l.lead)
  await expect(page.getByText("試験を終了しました。アーカイブの作成を依頼しました。")).toBeVisible()
  await expect(page.getByTestId("lifecycle-state")).toHaveText("終了")
  await expect(page.getByTestId("lifecycle-archive-status")).toHaveText("作成待ち")
  await expect(page.getByTestId("lifecycle-history")).toContainText("承認")
  await expect(page.getByTestId("study-closed-banner")).toContainText("この試験は終了しています")
  await expect(page.getByTestId("study-closed-banner").getByRole("link")).toHaveCount(0) // この画面では自分へのリンクを出さない
  await expect(page.getByTestId("lifecycle-archive-building")).toBeVisible()

  // 16-2: 検証ツール（Python）が動かないと、検証の段を 3 回やり直して失敗として記録する。LEAD_DM（承認の権限だけ）は作り直せない
  runArchiveJobs({ EDC_PYTHON: "/nonexistent/python3" })
  await page.reload()
  await expect(page.getByTestId("lifecycle-archive-status")).toHaveText("失敗")
  await expect(page.getByTestId("lifecycle-archive-error")).toContainText("検証: Error: 検証ツールを実行できません")
  await expect(page.getByTestId("lifecycle-archive")).toContainText("非盲検の部分の日時")
  await expect(page.getByTestId("lifecycle-archive-retry")).toHaveCount(0)

  // DM が確かめの窓から作り直す → 新しい番号で作成待ち（画面は 5 秒ごとに読み直す）→ 定期処理の後に検証済み
  await signIn(context, baseURL!, l.dm_cookie)
  await page.goto(l.lifecycle_path)
  const failedNumber = await page.getByTestId("lifecycle-archive").locator("code").first().textContent()
  await page.getByTestId("lifecycle-archive-retry").click()
  await page.getByTestId("lifecycle-archive-retry-submit").click()
  await expect(page.getByText(/アーカイブの作り直しを依頼しました（arc_[0-9A-Z]{26}）。/)).toBeVisible()
  await expect(page.getByTestId("lifecycle-archive-status")).toHaveText("作成待ち")
  await expect(page.getByTestId("lifecycle-archive").locator("code").first()).not.toHaveText(failedNumber ?? "")
  runArchiveJobs()
  await expect(page.getByTestId("lifecycle-archive-status")).toHaveText("検証済み", { timeout: 15_000 })
  const card = page.getByTestId("lifecycle-archive")
  await expect(card).toContainText("verify_archive.py 1.1")
  await expect(page.getByTestId("lifecycle-archive-building")).toHaveCount(0)
  const location = (await card.locator("code").nth(1).textContent()) ?? ""
  expect(location).toMatch(/^archive\/E2L-[A-Z0-9_-]+\/arc_[0-9A-Z]{26}$/)
  const manifest = JSON.parse(readFileSync(`${ARCHIVE_ROOT}/${location}/manifest.json`, "utf8")) as { format: string; files: { name: string }[] }
  expect(manifest.format).toBe("edc-archive/1")
  const names = manifest.files.map((f) => f.name)
  expect(names).toEqual(
    expect.arrayContaining(["tools/verify_archive.py", "crf/crf_blank.pdf", "crf/acrf.pdf", "audit/audit_chain.tsv", "db/users.jsonl", "casebooks/41.zip"]),
  )
  expect(names.some((n) => n.startsWith("data/csv/wide/"))).toBe(true)
  expect(existsSync(`${ARCHIVE_ROOT}/${location}/db_unblinded/manifest.json`)).toBe(true)

  // 試験の画面には帯と「終了とアーカイブ」へのリンク。施設の追加のボタンは隠さず、押すと「試験は終了しています」
  await signIn(context, baseURL!, l.dm_cookie)
  await page.goto(l.sites_path)
  const banner = page.getByTestId("study-closed-banner")
  await expect(banner).toContainText("変えるには再開の申請と承認が要ります")
  await expect(banner.getByRole("link", { name: "終了とアーカイブの画面へ" })).toHaveAttribute("href", l.lifecycle_path)
  await page.getByRole("link", { name: "施設の追加" }).click()
  await page.getByLabel("施設名（日本語）").fill("架空病院 42")
  await page.getByRole("button", { name: "追加する" }).click()
  await expect(page.getByText("試験は終了しています。変えるには、終了とアーカイブの画面で再開の申請と承認が要ります。")).toBeVisible()

  // 再開: DM が申請し、LEAD_DM が署名して承認すると実施中に戻り、帯が消え、アーカイブは無効
  await banner.getByRole("link", { name: "終了とアーカイブの画面へ" }).click()
  // 検証済みのアーカイブがあるので、確定と再開から選ぶ（16-4）
  await expect(page.getByTestId("lifecycle-request-form")).toContainText("検証済みのアーカイブを確定します")
  await page.getByTestId("lifecycle-kind-reopen").click()
  await expect(page.getByTestId("lifecycle-request-form")).toContainText("試験の再開の申請")
  await request(page, "監査の指摘でデータを直すため（通しのテスト）")
  await signIn(context, baseURL!, l.lead_cookie)
  await page.goto(l.lifecycle_path)
  await page.getByTestId("lifecycle-approve").click()
  await expect(page.getByTestId("sign-meaning")).toContainText("終了した試験を再開する")
  await sign(page, l.lead)
  await expect(page.getByText("試験を再開しました。")).toBeVisible()
  await expect(page.getByTestId("lifecycle-state")).toHaveText("実施中")
  await expect(page.getByTestId("lifecycle-archive-status")).toHaveText("無効")
  await expect(page.getByTestId("study-closed-banner")).toHaveCount(0)
  expect(errors).toEqual([])
})

test("検証済みのアーカイブの確定を承認すると、前提がそろった後に管理タスクがアーカイブと照合して DB から削除する（DS-13 6.3・9 章）", async ({
  page,
  context,
  baseURL,
}) => {
  test.setTimeout(600_000) // 定期処理と管理タスク（bin/rails）を何度も動かす
  const p = state().purge
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))

  // 終了の申請と承認 → 定期処理でアーカイブ（検証済み）
  await signIn(context, baseURL!, p.dm_cookie)
  await page.goto(p.lifecycle_path)
  await request(page, "最終解析のデータを固定したため（削除の通しのテスト）")
  await signIn(context, baseURL!, p.lead_cookie)
  await page.goto(p.lifecycle_path)
  await page.getByTestId("lifecycle-approve").click()
  await sign(page, p.lead)
  await expect(page.getByText("試験を終了しました。アーカイブの作成を依頼しました。")).toBeVisible()
  runArchiveJobs()
  await expect(page.getByTestId("lifecycle-archive-status")).toHaveText("検証済み", { timeout: 15_000 })
  await expect(page.getByTestId("lifecycle-request-form")).toHaveCount(0) // LEAD_DM（承認の権限だけ）は申請しない
  const card = page.getByTestId("lifecycle-archive")
  const number = (await card.locator("code").nth(0).textContent()) ?? ""
  const location = (await card.locator("code").nth(1).textContent()) ?? ""
  const manifestSha = (await card.locator("code").nth(2).textContent()) ?? ""
  const tablesSha = (await card.locator("code").nth(3).textContent()) ?? ""
  expect(tablesSha).toMatch(/^[0-9a-f]{64}$/)

  // DM: 確定と再開から確定を選んで申請する
  await signIn(context, baseURL!, p.dm_cookie)
  await page.goto(p.lifecycle_path)
  await expect(page.getByTestId("lifecycle-request")).toBeDisabled()
  await page.getByTestId("lifecycle-kind-finalize").click()
  await expect(page.getByTestId("lifecycle-request-form")).toContainText("アーカイブの確定の申請")
  await request(page, "アーカイブの中身を確かめたため（通しのテスト）")

  // LEAD_DM: 署名の窓に意味・manifest と表の要約値の SHA-256 → 承認すると確定・アーカイブ済み
  await signIn(context, baseURL!, p.lead_cookie)
  await page.goto(p.lifecycle_path)
  await page.getByTestId("lifecycle-approve").click()
  await expect(page.getByTestId("sign-meaning")).toContainText("アーカイブを確定し、照合の後に試験のデータを DB から削除する")
  await expect(page.getByTestId("lifecycle-sign-finalize")).toContainText(manifestSha)
  await expect(page.getByTestId("lifecycle-sign-finalize")).toContainText(tablesSha)
  await sign(page, p.lead)
  await expect(page.getByText("アーカイブを確定しました。")).toBeVisible()
  await expect(page.getByTestId("lifecycle-state")).toHaveText("アーカイブ済み")
  await expect(page.getByTestId("lifecycle-archive-status")).toHaveText("確定")
  await expect(page.getByTestId("study-closed-banner")).toContainText("アーカイブを確定しました")
  await expect(page.getByTestId("purge-ready-object_lock")).toHaveAttribute("data-ok", "false")
  await expect(page.getByTestId("lifecycle-purge-note")).toContainText("前提がそろうと")

  // 前提がそろう前の管理タスクは、揃えるジョブの名前を出して止まる
  const early = rails(["edc:archives:purge[" + p.oid + "]"])
  expect(early.status).toBe(1)
  expect(early.out).toContain("DB からの削除の前提がそろっていません")
  for (const job of ["edc:jobs:archives", "edc:jobs:audit_verify", "edc:jobs:sig_verify", "edc:jobs:audit_export"]) expect(early.out).toContain(job)

  // 定期処理: 保持期限の記録（画面は記録まで自動で読み直す）、連鎖の検証、署名の検証、外部保管
  runArchiveJobs()
  await expect(page.getByTestId("purge-ready-object_lock")).toHaveAttribute("data-ok", "true", { timeout: 15_000 })
  expect(rails(["edc:jobs:audit_verify"]).status).toBe(0)
  expect(rails(["runner", `Signatures::Verify.run(${p.study_id})`]).status).toBe(0)
  const exported = rails(["edc:jobs:audit_export"])
  expect(exported.out).toMatch(/書き出したオブジェクト [1-9]/)
  await page.reload()
  await expect(page.locator('[data-testid^="purge-ready-"][data-ok="true"]')).toHaveCount(4)
  await expect(page.getByTestId("lifecycle-purge-note")).toContainText("前提がそろいました")
  expect(existsSync(`${ARCHIVE_ROOT}/audit/${p.oid}`)).toBe(true)

  // 管理タスク: 照合して開始 → 切り離し → 追補 → 追補の後の独立した検証 → 照合して削除
  const done = rails(["edc:archives:purge[" + p.oid + "]"])
  expect(done.out).toContain("照合して開始しました")
  expect(done.out).toContain("区画を切り離しました（16 文）")
  expect(done.out).toContain("追補を置いた後の独立した検証に合格しました")
  expect(done.out).toContain(`試験 ${p.oid}（ID ${p.study_id}）のデータを DB から削除しました。`)
  expect(done.status).toBe(0)
  const addendum = JSON.parse(readFileSync(`${ARCHIVE_ROOT}/${location}/addendum/manifest.json`, "utf8")) as { format: string; files: { name: string }[] }
  expect(addendum.format).toBe("edc-archive-addendum/1")
  expect(addendum.files.map((f) => f.name)).toEqual(expect.arrayContaining(["addendum/audit_events.jsonl", "addendum/users.jsonl"]))
  const again = rails(["edc:archives:purge[" + p.oid + "]"])
  expect(again.status).toBe(0)
  expect(again.out).toContain("DB から削除済みです")
  // 削除の後も、毎日の連鎖の検証と外部保管は、切り離した監査証跡の末尾（切れ目）の次から続ける（DS-13 9 章）
  expect(rails(["edc:jobs:audit_verify"]).out).toMatch(/不一致 0・失敗 0/)
  expect(rails(["edc:jobs:audit_export"]).out).toMatch(/失敗 0/)

  // 試験の付与も消えたため、この画面は開けない（存在を推測させない 404）
  const res = await page.goto(p.lifecycle_path)
  expect(res?.status()).toBe(404)

  // 16-5: アーカイブの管理者が共通のサイドバーの「アーカイブ」から一覧 → 詳細
  await signIn(context, baseURL!, p.mgr_cookie)
  await page.goto("/")
  await page.getByRole("link", { name: "アーカイブ", exact: true }).click()
  await expect(page).toHaveURL(new RegExp(`${p.archives_path}$`))
  const row = page.getByTestId(`archive-row-${number}`)
  await expect(row).toContainText(p.oid)
  await expect(row).toContainText("DB から削除済み")
  await page.getByTestId(`archive-link-${number}`).click()
  await expect(page.getByTestId("archive-status")).toHaveText("DB から削除済み")

  // ファイルごとのダウンロード（盲検の部分・追補・非盲検。非盲検には印）。中身は置き場所のファイルと同じ
  await expect(page.getByTestId("archive-file-db/subjects.jsonl")).toHaveAttribute("data-part", "archive")
  await expect(page.getByTestId("archive-file-addendum/manifest.json")).toHaveAttribute("data-part", "addendum")
  const unblinded = page.getByTestId("archive-file-db_unblinded/manifest.json")
  await expect(unblinded).toHaveAttribute("data-part", "unblinded")
  await expect(unblinded).toContainText("非盲検")
  for (const name of ["manifest.json", "db_unblinded/manifest.json"]) {
    const [dl] = await Promise.all([page.waitForEvent("download"), page.getByTestId(`archive-download-${name}`).click()])
    expect(readFileSync((await dl.path())!)).toEqual(readFileSync(`${ARCHIVE_ROOT}/${location}/${name}`))
  }

  // 保存期間の延長: 新しい満了日（今の満了日の 1 年後）と理由 → 承認者が署名して承認 → 保持期限を延ばし直す
  const retain = (await page.getByTestId("archive-retain-until-value").textContent()) ?? ""
  const extended = `${Number(retain.slice(0, 4)) + 1}${retain.slice(4)}`
  await expect(page.getByTestId("archive-request-hint")).toContainText("満了日を延ばし")
  await page.getByTestId("archive-retain-until").fill(extended)
  await page.getByTestId("archive-retain-until").press("Tab")
  await page.getByTestId("archive-reason").fill("承認の日から 3 年後まで保存するため（通しのテスト）")
  await page.getByTestId("archive-request").click()
  await page.getByTestId("archive-request-submit").click()
  await expect(page.getByText("申請しました。アーカイブの承認の権限を持つ人にメールで知らせました。")).toBeVisible()
  await expect(page.getByTestId("archive-current-change")).toContainText(`${retain} → ${extended}`)
  await expect(page.getByTestId("archive-waiting")).toContainText("自分の申請")

  await signIn(context, baseURL!, p.apr_cookie)
  await page.goto(p.archives_path)
  await expect(page.getByTestId(`archive-pending-${number}`)).toHaveText("保存期間の延長")
  await page.getByTestId(`archive-link-${number}`).click()
  await expect(page.getByTestId("archive-download-manifest.json")).toHaveCount(0) // 承認者はダウンロードしない
  await page.getByTestId("archive-approve").click()
  await expect(page.getByTestId("sign-meaning")).toContainText("保存期間を延長する")
  await sign(page, p.apr)
  await expect(page.getByText("保存期間を延長しました。")).toBeVisible()
  await expect(page.getByTestId("archive-lock-pending")).toBeVisible()
  runArchiveJobs()
  await expect(page.getByTestId("archive-lock-pending")).toHaveCount(0, { timeout: 15_000 })
  await expect(page.getByTestId("archive-retain-until-value")).toHaveText(extended)

  // 満了日を昨日にする（テスト専用）→ 定期処理が満了前の通知（30 日前）を出す → 廃棄の申請と承認 → 定期処理が消して廃棄済み
  expect(rails([`edc:e2e:expire_archive[${p.oid}]`]).status).toBe(0)
  expect(rails(["edc:jobs:archives"]).out).toMatch(/満了前の通知 [1-9]/)
  await signIn(context, baseURL!, p.mgr_cookie)
  await page.goto(p.archives_path)
  await expect(page.getByTestId(`archive-row-${number}`)).toContainText("30 日前")
  await page.getByTestId(`archive-link-${number}`).click()
  await page.getByTestId("archive-kind-dispose").click()
  await page.getByTestId("archive-reason").fill("保存期間が満了し、延長の要否を確かめたため（通しのテスト）")
  await page.getByTestId("archive-request").click()
  await page.getByTestId("archive-request-submit").click()
  await expect(page.getByText("申請しました。アーカイブの承認の権限を持つ人にメールで知らせました。")).toBeVisible()

  await signIn(context, baseURL!, p.apr_cookie)
  await page.reload()
  await page.getByTestId("archive-approve").click()
  await expect(page.getByTestId("sign-meaning")).toContainText("保存期間が満了したアーカイブを廃棄する")
  await sign(page, p.apr)
  await expect(page.getByText("廃棄を承認しました。")).toBeVisible()
  await expect(page.getByTestId("archive-status")).toHaveText("廃棄中")
  runArchiveJobs()
  await expect(page.getByTestId("archive-status")).toHaveText("廃棄済み", { timeout: 15_000 })
  await expect(page.getByTestId("archive-disposal")).toContainText("消したオブジェクト")
  await expect(page.locator('[data-testid^="archive-download-"]')).toHaveCount(0)
  expect(existsSync(`${ARCHIVE_ROOT}/${location}`)).toBe(false)
  expect(existsSync(`${ARCHIVE_ROOT}/audit/${p.oid}`)).toBe(false)
  expect(errors).toEqual([])
})
