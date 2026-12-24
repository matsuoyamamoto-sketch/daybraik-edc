// 運用の確認（DS-14）: 本番の設定の 2 つの環境で、招待から公開・入力・割付・署名・出力・アーカイブまで。
// 止まった所から流し直せるよう、1 つのテストが 1 つの段（--grep で選べる）
import { spawn } from "node:child_process"
import { createHash } from "node:crypto"
import { readFileSync, writeFileSync } from "node:fs"
import { expect, test, type Browser, type Locator, type Page } from "@playwright/test"
import { zipEntry, type Zip } from "../e2e/zip"
import { activate, as, choose, complete, email, errors, fillDate, load, login, mail, OID, ops, OPS, protocolPdf, restore, save, select, sh, sign, today, URLS, type Env, type Role } from "./helpers"

test.describe.configure({ mode: "serial" })
test.afterEach(() => expect(errors).toEqual([]))

const path = (env: Env) => load()[`${env}Study`] as string

async function invite(page: Page, who: Role, roles: string[]) {
  await page.goto("/admin/users")
  await page.getByLabel("メールアドレス").fill(email(who))
  await page.getByRole("textbox", { name: "氏名", exact: true }).fill(`運用 ${who}`)
  for (const r of roles) await page.getByLabel(new RegExp(`^${r}（`)).check()
  await choose(page, select(page, "本人確認（必須）"), "職員名簿・人事情報")
  await page.getByRole("textbox", { name: "理由" }).fill("運用の確認の準備")
  await page.getByRole("button", { name: "招待する" }).click()
  await expect(page.getByText(`${email(who)} を招待しました。`)).toBeVisible()
}

async function firstAccounts(browser: Browser, env: Env) {
  ops(env, ["edc:admin:bootstrap"], { EMAIL: email("admin"), NAME: "運用 管理者", VERIFICATION: "staff_directory", REASON: "運用の確認の最初の管理者" })
  await activate(browser, env, "admin")
  await as(browser, env, "admin", async (page) => {
    await invite(page, "dm", [env === "uat" ? "STUDY_ADMIN" : "STUDY_CREATOR"])
    await invite(page, "lead", []) // 管理者権限なし。LEAD_DM は試験の作成で付く
  })
  await activate(browser, env, "dm")
  await activate(browser, env, "lead")
}

async function createStudy(browser: Browser, env: Env) {
  if (path(env)) return
  await as(browser, env, "dm", async (page) => {
    await page.goto("/studies/new")
    await expect(page.getByTestId(env === "uat" ? "uat-sites" : "production-note")).toBeVisible()
    await page.getByLabel("試験 OID").fill(OID)
    await page.getByLabel("試験名（日本語）").fill("運用の確認の架空試験")
    await page.getByLabel("DM のログイン ID").fill(email("dm"))
    await page.getByLabel("LEAD_DM（データマネジメント責任者）のログイン ID").fill(email("lead"))
    await page.getByRole("button", { name: "試験を作る" }).click()
    await expect(page.getByText(`試験 ${OID} を作りました。`)).toBeVisible()
    await page.goto("/")
    await page.getByTestId("studies").getByRole("link", { name: OID }).click()
    await expect(page).toHaveURL(/\/studies\/\d+$/)
    save((s) => (s[`${env}Study`] = new URL(page.url()).pathname))
  })
}

// 施設 → PI・CRC の招待（メール）→ 登録開始 → 1 例の入力 → 割付 → 署名
async function siteAndMembers(browser: Browser, env: Env) {
  await as(browser, env, "dm", async (page) => {
    await page.goto(`${path(env)}/sites`)
    await page.getByRole("link", { name: "施設の追加" }).click()
    await page.getByLabel("施設名（日本語）").fill("運用 架空病院")
    await page.getByRole("button", { name: "追加する" }).click()
    await expect(page.getByText("施設 001 を追加しました。")).toBeVisible()
    await page.goto(`${path(env)}/members`)
    for (const who of ["pi", "crc"] as const) {
      await page.getByLabel("メールアドレス").fill(email(who))
      await page.getByRole("textbox", { name: "氏名", exact: true }).fill(`運用 ${who}`)
      await choose(page, select(page, "ロール"), who === "pi" ? /^PI（/ : /^CRC（/)
      await choose(page, select(page, "施設"), /^001 /)
      await choose(page, select(page, "本人確認（必須）"), "職員名簿・人事情報")
      await page.getByRole("button", { name: "招待する" }).click()
      await expect(page.getByText(`${email(who)} を招待しました。`)).toBeVisible()
    }
  })
  for (const who of ["pi", "crc"] as const) await activate(browser, env, who)
  await as(browser, env, "dm", async (page) => {
    await page.goto(`${path(env)}/sites`)
    await page.getByRole("link", { name: "001", exact: true }).click()
    for (const label of ["審査委員会の承認", "実施医療機関の長の許可", "契約"]) await page.getByLabel(label, { exact: true }).check()
    await page.getByRole("button", { name: "変更する" }).click()
    await expect(page.getByText("施設を変更しました。")).toBeVisible()
    await choose(page, select(page, "変更後の状態"), "登録中")
    await page.getByRole("button", { name: "状態を変える" }).click()
    await expect(page.getByText("状態を 登録中 にしました。")).toBeVisible()
  })
}

async function subjectWork(browser: Browser, env: Env) {
  let subjectPath = ""
  let subjectNo = ""
  await as(browser, env, "crc", async (page) => {
    await page.goto(`${path(env)}/subjects`)
    await page.getByRole("button", { name: "症例を登録" }).click()
    await page.getByRole("button", { name: "登録する" }).click()
    const done = page.getByText(/症例 .+ を登録しました。/)
    await expect(done).toBeVisible()
    await expect(page).toHaveURL(/\/subjects\/\d+$/)
    subjectPath = new URL(page.url()).pathname
    subjectNo = (await done.textContent())!.replace(/^.*症例 (.+) を登録しました。.*$/, "$1")
    save((s) => (s[`${env}Subject`] = { path: subjectPath, no: subjectNo }))
    const scr = page.getByTestId("event-SCR")
    await scr.getByRole("button", { name: "Visit を開く" }).click()
    await expect(page.getByText("Visit を開きました。")).toBeVisible()
    await scr.getByRole("link", { name: "同意取得" }).click()
    await fillDate(page, "IC_MAIN.1.DSSTDAT", today)
    await complete(page)
    await page.getByTestId("form-next").click()
    await page.getByTestId("DM_MAIN.1.BRTHDAT").fill("1960-04-01")
    await page.getByRole("radio", { name: "男性" }).check()
    await complete(page)
    await page.getByTestId("form-next").click()
    await page.getByRole("radio", { name: "はい" }).check()
    await complete(page)
    await page.goto(page.url().replace(/\/forms\/IE$/, "/forms/ECOG"))
    await fillDate(page, "ECOG_MAIN.1.RSDAT", today)
    await page.getByRole("radio", { name: "0: 無症状で社会活動ができる" }).check()
    await complete(page)
    await page.goto(subjectPath)
    await choose(page, page.getByTestId("status-to"), "組み入れ")
    await page.getByLabel("適格性の確認日").fill(today)
    await page.getByLabel("適格性の確認日").press("Enter")
    await page.getByLabel("変更の理由").fill("適格性を確認した")
    await page.getByRole("button", { name: "状態を変える" }).click()
    await expect(page.getByText("状態を「組み入れ」にしました。")).toBeVisible()
    await page.getByTestId("event-RAND").getByRole("button", { name: "Visit を開く" }).click()
    await expect(page.getByText("Visit を開きました。")).toBeVisible()
  })
  await as(browser, env, "pi", async (page) => {
    await page.goto(subjectPath)
    const panel = page.getByTestId("randomization")
    await expect(panel.getByTestId("randomization-checks-all-ok")).toBeVisible()
    await panel.getByTestId("randomize-open").click()
    await page.getByTestId("randomize-submit").click()
    await expect(panel.getByTestId("randomization-done")).toHaveText("割付済み")
    const card = page.getByTestId("signature-card")
    await card.getByTestId("signature-sign").click()
    await sign(page, "pi")
    await expect(card.getByTestId("signature-status")).toContainText("署名済み")
  })
}

// 画面のリンクをクリックして保存する（EDC の権限の確かめ → 署名付き URL → S3。devenv/opscheck/aws_proxy.mjs）
async function fetchZip(row: Locator): Promise<Zip> {
  const link = row.getByTestId("export-file").filter({ hasText: /\.zip$/ })
  const [file] = await Promise.all([row.page().waitForEvent("download"), link.click()])
  expect(file.url()).toContain(":9297/")
  await row.getByTestId("export-password-show").click()
  const password = row.getByTestId("export-password")
  await expect(password).toHaveText(/^[2-9A-Z]{5}(-[2-9A-Z]{5}){3}$/)
  return { bytes: readFileSync((await file.path())!), password: await password.textContent() }
}

// 依頼するだけ（ワーカーが作る）→ 画面の読み直しで完了 → 暗号の zip を開く
async function exportData(browser: Browser, env: Env) {
  await as(browser, env, "dm", async (page) => {
    await page.goto(`${path(env)}/exports`)
    await page.getByTestId("export-submit").click()
    await expect(page.getByText(/出力を依頼しました（exp_/)).toBeVisible()
    const row = page.getByTestId("export-jobs").locator("tbody tr").first()
    await expect(row.getByTestId("export-status")).toHaveText("完了", { timeout: 240_000 })
    const zip = await fetchZip(row)
    expect(zip.password).not.toBeNull()
    const csv = zipEntry(zip, "csv/wide/SUBJECTS.csv").toString("utf8")
    expect(csv).toContain((load()[`${env}Subject`] as { no: string }).no)
    expect(zipEntry(zip, "EXPORT_RECORD_ja.pdf").subarray(0, 5).toString("latin1")).toBe("%PDF-")
  })
}

test("01 UAT: 最初の管理者 → DM・LEAD_DM の招待（メール・多要素認証）", ({ browser }) => firstAccounts(browser, "uat"))
test("02 本番環境: 最初の管理者 → DM・LEAD_DM の招待", ({ browser }) => firstAccounts(browser, "prod"))

test("03 UAT: 試験の作成 → プロトコルの原本（S3 と検査）→ spec の取り込み → レビュー → 展開", async ({ browser }) => {
  await createStudy(browser, "uat")
  const study = path("uat")
  const pdf = await protocolPdf(browser, "1.0")
  const specFile = `${OPS}/spec.yaml`
  writeFileSync(specFile, readFileSync("../spec/examples/sample_study.yaml", "utf8").replace(/^ {2}oid: EXAMPLE-001$/m, `  oid: ${OID}`))
  await as(browser, "uat", "dm", async (page) => {
    await page.goto(`${study}/protocols`)
    await page.getByRole("textbox", { name: "版", exact: true }).fill("1.0")
    const [chooser] = await Promise.all([page.waitForEvent("filechooser"), page.getByLabel(/^ファイル( \*)?$/).click()])
    await chooser.setFiles({ name: "protocol_v1.0.pdf", mimeType: "application/pdf", buffer: pdf })
    await page.getByRole("button", { name: "登録する" }).click()
    await expect(page.getByText("原本を登録しました。")).toBeVisible()
    const docs = page.getByTestId("protocol-documents")
    await expect(docs).toContainText("検査待ち")
    await expect(docs.getByRole("link", { name: "protocol_v1.0.pdf" })).toHaveCount(0) // 検査が済むまで取り出せない
    ops("uat", ["runner", "../devenv/opscheck/scan_tags.rb"])
    ops("uat", ["edc:jobs:malware_results"])
    await page.reload()
    await expect(docs).toContainText("検査済み")
    const [file] = await Promise.all([page.waitForEvent("download"), docs.getByRole("link", { name: "protocol_v1.0.pdf" }).click()])
    const got = readFileSync((await file.path())!)
    expect(createHash("sha256").update(got).digest("hex")).toBe(createHash("sha256").update(pdf).digest("hex"))

    await page.goto(`${study}/import`)
    const [yaml] = await Promise.all([page.waitForEvent("filechooser"), page.getByLabel("YAML ファイル").click()])
    await yaml.setFiles(specFile)
    await page.getByLabel("変更理由（5〜1000 文字。監査証跡に残る）").fill("最初の試験定義（運用の確認）")
    await page.getByRole("button", { name: "差分を確認する" }).click()
    await page.getByTestId("apply").click()
    await expect(page.getByText("改訂 r1 を作りました。")).toBeVisible()
  })
  await as(browser, "uat", "lead", async (page) => {
    await page.goto(`${study}/versions/r1`)
    await page.getByRole("tab", { name: /AI の変更とレビュー/ }).click()
    await page.getByTestId("ai-approve-all").click()
    await page.getByTestId("ai-approve-all-confirm").click()
    await expect(page.getByTestId("ai-changes-count")).toContainText("未レビュー 0 件")
  })
  await as(browser, "uat", "dm", async (page) => {
    await page.goto(`${study}/versions/r1`)
    await page.getByLabel("リリースの説明（5〜1000 文字）").fill("最初の UAT 展開（運用の確認）")
    await page.getByTestId("deploy-submit").click()
    await expect(page.getByText(/UAT 版 .+ を作り、UAT のフォームを付け替えました。/)).toBeVisible()
  })
})

test("04 UAT: 施設・PI と CRC の招待・登録開始", ({ browser }) => siteAndMembers(browser, "uat"))
test("05 UAT: 症例の入力 → 割付 → 署名", ({ browser }) => subjectWork(browser, "uat"))
test("06 UAT: データの出力（ワーカーと S3）", ({ browser }) => exportData(browser, "uat"))

test("07 UAT → 本番環境: 公開の申請（KMS の署名）→ 取り込み → 電子署名の承認 → 結果が UAT に戻る", async ({ browser }) => {
  await createStudy(browser, "prod")
  await as(browser, "uat", "dm", async (page) => {
    // UAT の試行がないと申請できない
    await page.goto(`${path("uat")}/release`)
    await expect(page.getByTestId("release-preconditions").locator("tr[data-ok='0']")).toContainText("UAT の試行")
    await page.goto(`${path("uat")}/check_runs`)
    await page.getByTestId("check-trial-submit").click()
    await expect(page.getByText(/UAT の試行（実行 \d+）を流しました。/)).toBeVisible()
    await page.goto(`${path("uat")}/release`)
    await expect(page.getByTestId("release-preconditions").locator("tr[data-ok='0']")).toHaveCount(0)
    await page.getByTestId("release-note").fill("最初の公開（運用の確認）")
    await page.getByTestId("release-submit").click()
    await expect(page.getByTestId("release-waiting")).toBeVisible()
    const no = (await page.getByTestId("release-package-no").textContent())!.trim()
    expect(ops("prod", ["edc:jobs:release_inbox"])).toContain("取り込み CR-")
    await mail("prod", email("lead"), /\/requests\/\d+/)
    await as(browser, "prod", "lead", async (prod) => {
      await prod.goto(`${path("prod")}/requests`)
      await prod.getByTestId("change-requests").getByRole("link").first().click()
      await expect(prod.getByTestId("publish-package")).toContainText(no)
      await prod.getByTestId("publish-approve").click()
      await sign(prod, "lead")
      await expect(prod.getByTestId("publish-approval")).toContainText("運用 lead")
      await expect(prod.getByTestId("publish-result-notice-sent")).toBeVisible()
    })
    ops("uat", ["edc:jobs:release_results"])
    await page.reload()
    await expect(page.getByTestId("release-published")).toHaveText("v1.0")
  })
  await as(browser, "prod", "dm", async (page) => {
    await page.goto(`${path("prod")}/protocols`) // 原本は公開のパッケージで届く
    await expect(page.getByTestId("protocol-documents")).toContainText("protocol_v1.0.pdf")
  })
})

test("08 本番環境: 施設・PI と CRC の招待・登録開始", ({ browser }) => siteAndMembers(browser, "prod"))
test("09 本番環境: 症例の入力 → 割付 → 署名", ({ browser }) => subjectWork(browser, "prod"))
test("10 本番環境: データの出力", ({ browser }) => exportData(browser, "prod"))

// ワーカーが出力のジョブを取った瞬間に、ワーカーの親と子をまとめて強制終了する（SIGKILL。展開でなく、突然の停止）
const killWorkerWhileBuilding = () => new Promise<void>((resolve, reject) => {
  const script = `p=$(cat ${OPS}/pids/worker_prod.pid); all="$(pgrep -P $p | tr '\\n' ' ') $p"
    for i in $(seq 3000); do
      [ "$(psql -XAt -d edc_ops_prod -c "SELECT count(*) FROM queue.solid_queue_claimed_executions c JOIN queue.solid_queue_jobs j ON j.id = c.job_id WHERE j.class_name = 'Exports::BuildJob'")" -gt 0 ] && kill -9 $all && exit 0; done; exit 1`
  spawn("bash", ["-c", script], { stdio: "inherit" }).on("exit", (code) => (code === 0 ? resolve() : reject(new Error("作業中のジョブをとらえられませんでした"))))
})

test("11 本番環境: 出力の途中でワーカーを、続けて web を強制終了しても、続きから終わりログインも残る", async ({ browser }) => {
  await as(browser, "prod", "dm", async (page) => {
    await page.goto(`${path("prod")}/exports`)
    // 作成は 1 つのトランザクションで外から見えないので、キューを見張って止める
    const killed = killWorkerWhileBuilding()
    await page.getByTestId("export-submit").click()
    await expect(page.getByText(/出力を依頼しました（exp_/)).toBeVisible()
    const row = page.getByTestId("export-jobs").locator("tbody tr").first()
    await killed
    sh(`kill -9 $(cat ${OPS}/pids/web_prod.pid)`)
    restore("start") // 動くまで待つだけ
    await page.reload()
    await expect(row.getByTestId("export-status")).not.toHaveText("完了")
    // 5 分ごとの定期処理の代わりに、画面が完了になるまで流す
    await expect(async () => {
      ops("prod", ["edc:jobs:resume"])
      ops("prod", ["edc:jobs:exports"])
      await page.reload()
      await expect(row.getByTestId("export-status")).toHaveText("完了", { timeout: 1000 })
    }).toPass({ timeout: 480_000 })
    expect(zipEntry(await fetchZip(row), "csv/wide/SUBJECTS.csv").length).toBeGreaterThan(0)
  })
  ops("prod", ["edc:jobs:queue_check"])
})

const registerSubject = async (page: Page) => {
  await page.goto(`${path("prod")}/subjects`)
  await page.getByRole("button", { name: "症例を登録" }).click()
  await page.getByRole("button", { name: "登録する" }).click()
  const done = page.getByText(/症例 .+ を登録しました。/)
  await expect(done).toBeVisible()
  return (await done.textContent())!.replace(/^.*症例 (.+) を登録しました。.*$/, "$1")
}

test("12 本番環境: 控え → 後の入力と外部保管 → 壊れたとして復元（OP-02）→ 検証 → ログインし直して入れ直す", async ({ browser }) => {
  for (const job of ["audit_verify", "sig_verify", "rand_verify", "audit_export"]) ops("prod", [`edc:jobs:${job}`])
  restore("backup")
  let lost = ""
  await as(browser, "prod", "crc", async (page) => { lost = await registerSubject(page) })
  expect(ops("prod", ["edc:jobs:audit_export"])).toMatch(/書き出したオブジェクト [1-9]/) // 戻す時刻より後の外部保管

  expect(restore("restore")).toContain(OID) // 前後の一覧に違い（試験の監査証跡の末尾）が出る
  for (const job of ["audit_verify", "sig_verify", "rand_verify"]) ops("prod", [`edc:jobs:${job}`])
  const names = { PERFORMED_BY: "運用 管理者", CONFIRMED_BY: "運用 QA", REASON: "運用の確認の復元" }
  const found = ops("prod", ["edc:audit:branch"], names)
  expect(found).toContain("外れた ")
  const sha = found.match(/SHA256=([0-9a-f]{64})/)![1]
  expect(ops("prod", ["edc:audit:branch"], { ...names, SHA256: sha })).toContain("登録しました")
  expect(ops("prod", ["edc:access:revoke_all"], { REASON: "運用の確認の復元" })).toMatch(/[1-9]\d* 人を終わらせました/)
  restore("start")

  await as(browser, "prod", "crc", async (page) => {
    await page.goto(`${path("prod")}/subjects`)
    await expect(page).toHaveURL(`${URLS.prod}/login?reason=admin`) // 前のログインは終わっている
    await login(page, "prod", "crc")
    await page.goto(`${path("prod")}/subjects`)
    await expect(page.getByText(lost)).toHaveCount(0)
    expect(await registerSubject(page)).toBe(lost) // 症例番号は元と同じ
  })
  for (const who of ["admin", "dm", "lead", "pi"] as const) await as(browser, "prod", who, (page) => login(page, "prod", who))
  expect(ops("prod", ["edc:jobs:audit_export"])).toMatch(/失敗 0/)
  expect(ops("prod", ["edc:jobs:audit_verify"])).toMatch(/不一致 0・失敗 0/)
})

test("13 本番環境: 試験のロック → キーオープン（DM 申請・LEAD_DM 承認）→ 割付群の入った出力", async ({ browser }) => {
  await as(browser, "prod", "dm", async (page) => {
    await page.goto(path("prod"))
    await page.getByTestId("lock-menu").click()
    await page.getByTestId("lock-apply-lock").click()
    await page.getByTestId("lock-reason").fill("最終解析のためのデータの固定")
    await page.getByTestId("lock-submit").click()
    await expect(page.getByText("ロックしました。")).toBeVisible()
    await page.goto(`${path("prod")}/key_open`)
    await page.getByTestId("key-open-reason").fill("最終解析を始めるため")
    await page.getByTestId("key-open-request").click()
    await sign(page, "dm")
    await expect(page.getByTestId("key-open-state")).toHaveText("承認待ち")
  })
  await as(browser, "prod", "lead", async (page) => {
    await page.goto(`${path("prod")}/key_open`)
    await page.getByTestId("key-open-comment").fill("ロックと割付の数を確かめた")
    await page.getByTestId("key-open-approve").click()
    await sign(page, "lead")
    await expect(page.getByTestId("key-open-state")).toHaveText("キーオープン済み")
  })
  await exportData(browser, "prod")
})

test("14 本番環境: 終了 → アーカイブ（S3 の Object Lock・独立した検証）→ 確定 → DB からの削除 → アーカイブから取り出す", async ({ browser }) => {
  const lifecycle = `${path("prod")}/lifecycle`
  const request = (page: Page, reason: string) => as(browser, "prod", "dm", async (dm) => {
    await dm.goto(lifecycle)
    if (await dm.getByTestId("lifecycle-kind-finalize").count()) await dm.getByTestId("lifecycle-kind-finalize").click()
    await dm.getByTestId("lifecycle-reason").fill(reason)
    await dm.getByTestId("lifecycle-request").click()
    await dm.getByTestId("lifecycle-request-submit").click()
    await expect(dm.getByText("申請しました。承認できる人にメールで知らせました。")).toBeVisible()
    await page.reload()
  })
  await as(browser, "prod", "lead", async (page) => {
    await page.goto(lifecycle)
    await request(page, "最終解析のデータを固定したため")
    await page.getByTestId("lifecycle-approve").click()
    await sign(page, "lead")
    await expect(page.getByTestId("lifecycle-state")).toHaveText("終了")
    await expect(page.getByTestId("lifecycle-archive-status")).toHaveText("検証済み", { timeout: 300_000 })
    await request(page, "アーカイブの中身を確かめたため")
    await page.getByTestId("lifecycle-approve").click()
    await sign(page, "lead")
    await expect(page.getByTestId("lifecycle-state")).toHaveText("アーカイブ済み")
    for (const job of ["archives", "audit_verify", "sig_verify", "audit_export"]) ops("prod", [`edc:jobs:${job}`])
    await expect(async () => {
      await page.reload()
      await expect(page.locator('[data-testid^="purge-ready-"][data-ok="true"]')).toHaveCount(4, { timeout: 1000 })
    }).toPass({ timeout: 60_000 })
  })
  const done = ops("prod", [`edc:archives:purge[${OID}]`])
  expect(done).toContain("追補を置いた後の独立した検証に合格しました")
  expect(done).toContain("のデータを DB から削除しました。")

  await as(browser, "prod", "admin", async (page) => {
    await page.goto("/admin/users")
    await page.getByRole("link", { name: email("admin") }).click()
    const grant = page.getByTestId("global-role-grant")
    await grant.getByLabel(/^ARCHIVE_MGR（/).check()
    await grant.getByRole("textbox", { name: "理由" }).fill("アーカイブの担当")
    await grant.getByRole("button", { name: "付ける" }).click()
    await expect(page.getByText("管理者権限を付けました。")).toBeVisible()
    await page.goto("/")
    await page.getByRole("link", { name: "アーカイブ", exact: true }).click()
    await page.locator('[data-testid^="archive-link-"]').first().click()
    await expect(page.getByTestId("archive-status")).toHaveText("DB から削除済み")
    const href = await page.getByTestId("archive-download-manifest.json").getAttribute("href")
    const manifest = (await (await page.request.get(href!)).json()) as { format: string }
    expect(manifest.format).toBe("edc-archive/1")
  })
  for (const job of ["audit_verify", "audit_export"]) expect(ops("prod", [`edc:jobs:${job}`])).toMatch(/失敗 0/)
  ops("prod", ["edc:jobs:queue_check"])
  ops("uat", ["edc:jobs:queue_check"])
})
