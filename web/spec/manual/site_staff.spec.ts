// 操作マニュアル「施設の担当者」（../manual/site_staff.md）の画像を、手順のとおりに操作しながら撮る。文にあるボタンの名前・動きが
// 画面と違えばここで落ちる。画像は ../manual/images/site_staff/*.png（撮り方は ../manual/README.md）
import { expect, test } from "@playwright/test"
import { freshCode, login, readState, shooter, totp, type Person } from "./support"

type Target = { no: string; path: string }
type State = {
  study: string
  crc: Person
  pi: Person
  invitation_path: string
  study_path: string
  subjects_path: string
  queries_path: string
  signatures_path: string
  members_path: string
  account_path: string
  exports_path: string
  today: string
  signable: Target
  ready: Target
  ae_path: string
  planned: Target
}

const state = () => readState<State>()
const shot = shooter("site_staff")

test.describe.configure({ mode: "serial" })

test("1 章: 招待のリンクから使い始める", async ({ page }) => {
  const s = state()
  await page.goto(s.invitation_path)
  await expect(page.getByRole("heading", { name: "アカウントの有効化" })).toBeVisible()
  await shot(page, "01_invitation_password")
  const password = "Mihon-2026-Start"
  await page.getByRole("textbox", { name: "新しいパスワード", exact: true }).fill(password)
  await page.getByRole("textbox", { name: "新しいパスワード（確認）" }).fill(password)
  await page.getByRole("button", { name: "次へ" }).click()
  await expect(page.getByTestId("totp-qr")).toBeVisible()
  const secret = (await page.getByTestId("totp-secret").textContent())!
  await shot(page, "02_invitation_mfa")
  await page.getByRole("textbox", { name: "確認コード" }).fill(totp(secret))
  await page.getByRole("button", { name: "登録する" }).click()
  await expect(page.getByTestId("recovery-codes")).toBeVisible()
  await shot(page, "03_recovery_codes")
  await page.getByRole("link", { name: "書き写したので次へ進む" }).click()
  await expect(page.getByRole("heading", { name: "試験の一覧" })).toBeVisible()
})

test("2 章: ログインとホーム", async ({ page }) => {
  const s = state()
  await page.goto("/login")
  await page.getByRole("textbox", { name: "ログイン ID" }).fill(s.crc.login)
  await shot(page, "04_login")
  await page.getByRole("textbox", { name: "パスワード", exact: true }).fill(s.crc.password)
  await page.getByRole("button", { name: "ログイン", exact: true }).click()
  await expect(page.getByRole("textbox", { name: "確認コード" })).toBeVisible()
  await shot(page, "05_login_code")
  await page.getByRole("textbox", { name: "確認コード" }).fill(await freshCode(page, s.crc))
  await page.getByRole("button", { name: "確認", exact: true }).click()
  await expect(page.getByTestId("studies").getByRole("link", { name: s.study })).toBeVisible()
  await shot(page, "06_home")
  await page.getByTestId("studies").getByRole("link", { name: s.study }).click()
  await page.getByTestId("user-menu").click()
  await expect(page.getByRole("menuitem", { name: "アカウント" })).toBeVisible()
  await expect(page.getByRole("menuitem", { name: "ログアウト" })).toBeVisible()
  await page.keyboard.press("Escape")
  await page.goto(s.account_path)
  await expect(page.getByTestId("account-display-form")).toBeVisible()
  await expect(page.getByText("復旧コードを作り直す")).toBeVisible()
  await shot(page, "07_account")
})

test("3〜6 章: 症例の登録、入力、チェックとクエリ（CRC）", async ({ browser }) => {
  test.setTimeout(240_000)
  const s = state()
  const page = await login(browser, s.crc)

  // 症例一覧と登録
  await page.goto(s.subjects_path)
  await expect(page.getByTestId("subject-grid").getByRole("row").filter({ hasText: s.planned.no })).toContainText("期限切れ")
  await shot(page, "08_subjects")
  await page.getByRole("button", { name: "症例を登録" }).click()
  const register = page.getByRole("dialog")
  await expect(register.getByText("氏名などの個人情報は入力しません。")).toBeVisible()
  await shot(page, "09_register", register)
  await register.getByRole("button", { name: "登録する" }).click()
  await expect(page.getByText("症例 01-005 を登録しました。")).toBeVisible()
  await expect(page.getByTestId("event-SCR").getByText("開いていません")).toBeVisible()
  await shot(page, "10_subject_new")

  // Visit を開く・閉じて戻す
  await page.getByTestId("event-SCR").getByRole("button", { name: "Visit を開く" }).click()
  await expect(page.getByText("Visit を開きました。")).toBeVisible()
  await expect(page.getByTestId("close-event-SCR-1")).toBeVisible()
  await shot(page, "11_visit_open", page.getByTestId("event-SCR"))
  const subjectUrl = page.url()

  // 同意取得: 入力して入力完了
  await page.getByTestId("event-SCR").getByRole("link", { name: "同意取得" }).click()
  await page.getByTestId("IC_MAIN.1.DSSTDAT").fill(s.today)
  await page.keyboard.press("Tab")
  await expect(page.getByTestId("form-dirty")).toBeVisible()
  await shot(page, "12_form_entry")
  await page.getByTestId("form-complete").click()
  await expect(page.getByTestId("form-save-complete")).toBeVisible()

  // 患者背景: 一時保存、日の不明、自動計算
  await page.getByTestId("form-next").click()
  await page.getByTestId("DM_MAIN.1.BRTHDAT").fill("1968-07-UN")
  await page.getByRole("radio", { name: "女性" }).check()
  await page.getByTestId("form-save").click()
  await expect(page.getByText("フォームを保存しました。")).toBeVisible()
  await page.getByTestId("form-complete").click()
  await expect(page.getByTestId("form-save-complete")).toBeVisible()

  // 適格性: いいえ → 満たさなかった基準の欄が出る → はい に戻して入力完了
  await page.getByTestId("form-next").click()
  await page.getByRole("radio", { name: "はい" }).check()
  await page.getByTestId("form-complete").click()
  await expect(page.getByTestId("form-save-complete")).toBeVisible()

  // バイタルサイン: チェックに合わない値 → 警告 → 入力完了の確かめ → クエリ
  await page.getByTestId("form-next").click()
  await page.getByTestId("VS_MAIN.1.VSDAT").fill(s.today)
  await page.keyboard.press("Tab")
  await page.getByTestId("VS_MAIN.1.SYSBP").fill("230")
  await page.getByTestId("VS_MAIN.1.DIABP").fill("84")
  await page.getByTestId("VS_MAIN.1.PULSE").fill("76")
  await page.getByTestId("VS_MAIN.1.WEIGHT-not-done").check()
  await page.getByTestId("form-save").click()
  await expect(page.getByText("フォームを保存しました。")).toBeVisible()
  await expect(page.getByText("収縮期血圧が想定範囲（80-200 mmHg）外です。ご確認ください。")).toBeVisible()
  await shot(page, "13_form_warning")
  await page.getByTestId("form-complete").click()
  const confirm = page.getByRole("dialog", { name: "入力完了にします" })
  await expect(confirm).toContainText("チェックに合わない値が 1 件あります")
  await shot(page, "14_confirm_complete", confirm)
  await confirm.getByRole("button", { name: "入力完了にする" }).click()
  await expect(page.getByText("チェックに合わない 1 件をクエリにしました。")).toBeVisible()

  // 入力完了の後の修正: 理由の欄が出る。履歴
  await page.getByTestId("VS_MAIN.1.PULSE").fill("78")
  await page.getByTestId("VS_MAIN.1.PULSE-reason").fill("転記の誤り")
  await page.getByTestId("VS_MAIN.1.PULSE-reason").scrollIntoViewIfNeeded()
  await shot(page, "15_change_reason")
  await page.getByTestId("form-save-complete").click()
  await expect(page.getByText("修正を保存しました（入力完了のまま）。")).toBeVisible()
  await page.locator("[data-cell='VS_MAIN.1.PULSE']").getByRole("button", { name: "値の履歴" }).click()
  await expect(page.getByTestId("history-table")).toContainText("転記の誤り")
  await shot(page, "16_history", page.getByRole("dialog"))
  await page.keyboard.press("Escape")

  // ECOG → 症例の画面で組み入れ
  await page.getByTestId("form-next").click()
  await page.getByTestId("ECOG_MAIN.1.RSDAT").fill(s.today)
  await page.keyboard.press("Tab")
  await page.getByRole("radio", { name: /^0: / }).check()
  await page.getByTestId("form-complete").click()
  await expect(page.getByTestId("form-save-complete")).toBeVisible()
  await page.goto(subjectUrl)
  await page.getByTestId("status-to").click()
  await page.getByRole("option", { name: "組み入れ" }).click()
  await page.getByRole("textbox", { name: "適格性の確認日" }).fill(s.today)
  await page.keyboard.press("Tab")
  await page.getByRole("textbox", { name: "変更の理由" }).fill("適格性を確認")
  const status = page.locator(".mantine-Card-root").filter({ has: page.getByRole("heading", { name: "状態の変更" }) })
  await shot(page, "17_status_change", status)
  await status.getByRole("button", { name: "状態を変える" }).click()
  await expect(page.getByText("状態を「組み入れ」にしました。")).toBeVisible()

  // 有害事象（行ごと）
  await page.goto(s.ae_path)
  await expect(page.getByTestId("form-row-level")).toBeVisible()
  await page.getByTestId("row-toggle-AE_MAIN-1").click()
  await expect(page.getByTestId("AE_MAIN.1.AETERM")).toBeVisible()
  await expect(page.getByTestId("row-save-AE_MAIN-1")).toBeVisible()
  await expect(page.getByTestId("row-complete-AE_MAIN-1")).toBeVisible()
  await page.setViewportSize({ width: 1280, height: 1250 })
  await shot(page, "18_log_rows")
  await page.setViewportSize({ width: 1440, height: 860 })

  // クエリの一覧と回答
  await page.goto(s.queries_path)
  const row = page.getByTestId("queries").getByRole("row").filter({ hasText: "発疹の部位" })
  await row.click()
  const panel = page.getByTestId("query-panel")
  await expect(panel.getByText("発疹の部位を原資料でご確認ください。").first()).toBeVisible()
  await expect(panel.getByRole("button", { name: "送る" })).toBeVisible()
  await panel.getByRole("textbox").fill("原資料を確認しました。部位は前腕です。")
  await shot(page, "19_query_answer")
  await panel.getByRole("button", { name: "送る" }).click()
  await expect(page.getByText(/Q-\d+ に回答しました/)).toBeVisible()
  await page.setViewportSize({ width: 1280, height: 800 })

  // Visit の予定
  await page.goto(s.planned.path)
  await expect(page.getByTestId("event-FU")).toContainText("期限切れ")
  await shot(page, "20_schedule", page.getByTestId("event-FU"))

  // 出力（自分の施設の記録だけ）は開ける
  await page.goto(s.exports_path)
  await expect(page.getByRole("heading", { name: "出力" }).first()).toBeVisible()
})

test("7〜9 章: 割付、署名、施設の担当者の招待（責任医師）", async ({ browser }) => {
  test.setTimeout(180_000)
  const s = state()
  const page = await login(browser, s.pi)

  // 割付
  await page.goto(s.ready.path)
  const rand = page.getByTestId("randomization").first()
  await expect(rand.getByTestId("randomization-checks-all-ok")).toBeVisible()
  await rand.scrollIntoViewIfNeeded()
  await shot(page, "21_randomization", page.getByTestId("event-RAND"))
  await rand.getByTestId("randomize-open").click()
  const confirm = page.getByRole("dialog", { name: "割付の確認" })
  await expect(confirm).toContainText("割付は取り消せません")
  await shot(page, "22_randomize_confirm", confirm)
  await confirm.getByTestId("randomize-submit").click()
  await expect(page.getByText(new RegExp(`${s.ready.no}.*割り付けました`))).toBeVisible()
  await rand.getByTestId("unblind-open").click()
  await expect(page.getByTestId("unblind-reason")).toBeVisible()
  await shot(page, "23_unblind", page.getByRole("dialog", { name: "緊急キーオープン" }))
  await page.getByTestId("unblind-dialog").getByRole("button", { name: "やめる" }).click()

  // 署名: 一覧と、症例のカード → 再認証
  await page.goto(s.signatures_path)
  await expect(page.getByTestId(`signature-row-${s.signable.no}`)).toBeVisible()
  await shot(page, "24_signatures")
  await page.goto(s.signable.path)
  const card = page.getByTestId("signature-card")
  await card.getByTestId("signature-sign").click()
  const sign = page.getByRole("dialog", { name: "責任医師の署名" })
  await expect(sign.getByTestId("sign-login")).toBeVisible()
  await shot(page, "25_sign_dialog", sign)
  await sign.getByTestId("sign-login").fill(s.pi.login)
  await sign.getByTestId("sign-password").fill(s.pi.password)
  await sign.getByTestId("sign-submit").click()
  await expect(page.getByText("1 件に署名しました。")).toBeVisible()
  await shot(page, "26_signed", card)

  // 施設の担当者
  await page.goto(s.members_path)
  await expect(page.getByTestId("members")).toBeVisible()
  await expect(page.getByRole("button", { name: "招待する" })).toBeVisible()
  await page.setViewportSize({ width: 1280, height: 1150 })
  await shot(page, "27_members")
})
