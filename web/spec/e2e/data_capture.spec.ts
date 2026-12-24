// 症例とデータ入力の画面の通しのテスト（DS-05 17 章のシステムテスト。URS-DAT-004・005）
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext } from "@playwright/test"

type State = {
  cookie: { name: string; value: string }
  study: string
  subjects_path: string
  subject_path: string
  form_path: string
  first_subject: string
  end_subject_path: string
}

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

// ログイン済みのセッションの Cookie（__Host- は Secure・Path=/・Domain なしが要る）。ホスト名（先頭に . なし = そのホストだけ）と Path で渡す
async function signIn(context: BrowserContext, baseURL: string) {
  const { cookie } = state()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

test.beforeEach(async ({ context, baseURL }) => {
  await signIn(context, baseURL!)
})

test("症例一覧: 症例 × Visit の表に Visit の状態を示す（URS-DAT-004）", async ({ page }) => {
  const s = state()
  await page.goto(s.subjects_path)
  await expect(page.getByRole("heading", { name: `${s.study} 症例一覧` })).toBeVisible()
  const grid = page.getByTestId("subject-grid")
  const row = grid.getByRole("row").filter({ hasText: s.first_subject })
  await expect(row.getByText("入力中")).toBeVisible() // SCR: VS は入力完了、ほかのフォームは未作成
  await expect(page.getByText("9 例")).toBeVisible() // 準備の症例 2 例と、割り付けられる症例（DS-09）、署名する症例 3 例（DS-10）、観察終了の症例（DS-05 4.2）、同意撤回の症例（7 章）、予定の症例（7.2）
  await row.getByRole("link", { name: s.first_subject }).click()
  await expect(page).toHaveURL(new RegExp(`${s.subject_path}$`))
  await expect(page.getByText(`症例 ${s.first_subject}`)).toBeVisible()
})

test("症例一覧: 幅が足りなければ列を縮めずに表の中で横にスクロールし、状態のバッジの文字を切らない", async ({ page }) => {
  const s = state()
  await page.setViewportSize({ width: 900, height: 800 })
  await page.goto(s.subjects_path)
  const grid = page.getByTestId("subject-grid")
  await expect(grid.getByRole("row").filter({ hasText: s.first_subject })).toBeVisible()
  const widths = await page.getByTestId("subject-grid-scroll").evaluate((root) => {
    const table = root.querySelector("table")!
    const cut = [...table.querySelectorAll<HTMLElement>(".mantine-Badge-label")]
      .filter((l) => l.scrollWidth > l.clientWidth + 1)
      .map((l) => l.textContent)
    return { table: table.getBoundingClientRect().width, root: root.getBoundingClientRect().width, cut }
  })
  expect(widths.cut).toEqual([]) // 治療終了（観察中）などの長い状態も切らない
  expect(widths.table).toBeGreaterThan(widths.root) // 収まらない分は横にスクロールする
  await grid.getByRole("columnheader", { name: "クエリ" }).scrollIntoViewIfNeeded()
  await expect(grid.getByRole("columnheader", { name: "クエリ" })).toBeInViewport()
})

test("症例一覧: 見出しは、その列のバッジ・値と同じ真ん中にそろう", async ({ page }) => {
  const s = state()
  await page.goto(s.subjects_path)
  const grid = page.getByTestId("subject-grid")
  await expect(grid.getByRole("row").filter({ hasText: s.first_subject })).toBeVisible()
  // 文字の実際の幅（テキストノードの範囲）の中心を、見出しとセルで比べる（ブロックの要素の幅ではなく）。
  // Visit の予定の印（DS-05 7.2）は左に暦のアイコンがあって文字が右に寄るため除き、下で印の箱の中心を比べる
  const gaps = await grid.evaluate((table) => {
    const center = (el: Element) => {
      const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT)
      let l = Infinity
      let r = -Infinity
      for (let n = walker.nextNode(); n; n = walker.nextNode()) {
        if (!n.textContent?.trim() || n.parentElement?.closest("[data-testid^='schedule-']")) continue
        const range = document.createRange()
        range.selectNodeContents(n)
        const b = range.getBoundingClientRect()
        l = Math.min(l, b.left)
        r = Math.max(r, b.right)
      }
      return l === Infinity ? null : (l + r) / 2
    }
    const heads = [...table.querySelectorAll("thead th")]
    const cells = [...table.querySelector("tbody tr")!.querySelectorAll("td")]
    return heads.map((th, i) => {
      const a = center(th)
      const b = cells[i] ? center(cells[i]) : null
      return { head: th.textContent, gap: a === null || b === null ? 0 : Math.round(Math.abs(a - b)) }
    })
  })
  expect(gaps.filter((g) => g.gap > 2)).toEqual([])
  expect(gaps.map((g) => g.head)).toContain("状態")
  // 予定の印は、箱（セルの幅いっぱい）の中心が見出しの文字の中心とそろう
  const marks = await grid.evaluate((table) => {
    const heads = [...table.querySelectorAll("thead th")]
    return [...table.querySelectorAll<HTMLElement>("tbody [data-testid^='schedule-']")].map((badge) => {
      const td = badge.closest("td")!
      const th = heads[[...td.parentElement!.children].indexOf(td)]
      const range = document.createRange()
      range.selectNodeContents(th)
      const h = range.getBoundingClientRect()
      const b = badge.getBoundingClientRect()
      return Math.round(Math.abs((h.left + h.right) / 2 - (b.left + b.right) / 2))
    })
  })
  expect(marks.length).toBeGreaterThan(0)
  expect(marks.filter((gap) => gap > 2)).toEqual([])
  // 状態のバッジも Visit のバッジと同じく、セルの幅いっぱい（同じ高さ。状態のバッジ同士も同じ幅）
  const fill = await grid.evaluate((table) => {
    const col = [...table.querySelectorAll("thead th")].findIndex((th) => th.textContent === "状態")
    const inner = (td: HTMLElement) => {
      const cs = getComputedStyle(td)
      return td.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight)
    }
    return [...table.querySelectorAll("tbody tr")].map((tr) => {
      const status = tr.querySelectorAll<HTMLElement>("td")[col]
      // バッジが 1 つだけのセルの Visit のバッジ（予定の印と 2 つ並ぶセルはどちらも小さくする。2026-12-15 のユーザーの指示）
      const visit = [...tr.querySelectorAll<HTMLElement>("td.edc-grid-cell .edc-grid-badges")]
        .filter((stack) => stack.querySelectorAll(".mantine-Badge-root").length === 1)
        .map((stack) => stack.querySelector<HTMLElement>(".mantine-Badge-root:not([data-testid^='schedule-'])"))
        .find((b) => b !== null)
      const badge = status.querySelector<HTMLElement>(".mantine-Badge-root")!
      return {
        gap: Math.round(Math.abs(badge.getBoundingClientRect().width - inner(status))),
        width: Math.round(badge.getBoundingClientRect().width),
        height: Math.round(badge.getBoundingClientRect().height),
        visitHeight: visit ? Math.round(visit.getBoundingClientRect().height) : null,
      }
    })
  })
  expect(fill.filter((f) => f.gap > 1)).toEqual([])
  expect(new Set(fill.map((f) => f.width)).size).toBe(1)
  expect(fill.filter((f) => f.visitHeight !== null && f.visitHeight !== f.height)).toEqual([])
})

test("症例一覧: 表の高さは窓の下端までで、表の中で縦横にスクロールしても見出しの行と症例番号の列は止まっている", async ({ page }) => {
  const s = state()
  await page.setViewportSize({ width: 900, height: 800 })
  await page.goto(s.subjects_path)
  const scroll = page.getByTestId("subject-grid-scroll")
  await expect(page.getByTestId("subject-grid").getByRole("row").filter({ hasText: s.first_subject })).toBeVisible()
  // 窓の下端まで（症例が多くても横のスクロールバーが窓の中に見える）
  const fit = await scroll.evaluate((root) => {
    const top = root.getBoundingClientRect().top + window.scrollY
    return { max: parseFloat(getComputedStyle(root).maxHeight), room: window.innerHeight - top }
  })
  expect(fit.max).toBeLessThanOrEqual(fit.room)
  expect(fit.max).toBeGreaterThan(fit.room - 100)

  // 低い窓では表の中で縦にもスクロールする。いちばん右下までスクロールしても、見出しと症例番号の列は表の左上に残る
  await page.setViewportSize({ width: 900, height: 420 })
  // 窓の大きさが変わったら高さを測り直す（resize の後の再描画を待つ）
  await expect.poll(() => scroll.evaluate((root) => root.scrollHeight > root.clientHeight)).toBe(true)
  const after = await scroll.evaluate(async (root) => {
    const box = root.getBoundingClientRect()
    const scrolls = { y: root.scrollHeight > root.clientHeight, x: root.scrollWidth > root.clientWidth }
    root.scrollTo(root.scrollWidth, root.scrollHeight)
    await new Promise((r) => requestAnimationFrame(() => r(null)))
    const head = root.querySelector("thead th")!.getBoundingClientRect()
    const cells = [...root.querySelectorAll("tbody tr")].map((tr) => tr.querySelector("td")!.getBoundingClientRect())
    const last = cells[cells.length - 1]
    return { scrolls, headTop: head.top - box.top, headLeft: head.left - box.left, cellLeft: last.left - box.left }
  })
  expect(after.scrolls).toEqual({ y: true, x: true })
  expect(Math.abs(after.headTop)).toBeLessThan(2)
  expect(Math.abs(after.headLeft)).toBeLessThan(2)
  expect(Math.abs(after.cellLeft)).toBeLessThan(2)
})

test("フォーム入力: 表示条件はサーバで評価し、未保存の入力があれば画面を離れる前に確かめる（URS-DAT-005）", async ({ page }) => {
  const s = state()
  await page.goto(s.form_path)
  const unmet = page.getByTestId("group-IE_UNMET")
  await page.getByRole("radio", { name: "いいえ" }).check()
  await unmet.getByRole("button", { name: "行を追加" }).click()
  await expect(page.getByTestId("IE_UNMET.n1.IETESTCD")).toBeVisible()
  await page.getByRole("radio", { name: "はい" }).check()
  await expect(page.getByTestId("IE_UNMET.n1.IETESTCD")).toHaveCount(0) // show_if: IE.IEYN == 'N'

  // 下の帯の左に未保存の印（段階 24-3）
  await expect(page.getByTestId("form-dirty")).toHaveText("保存していない入力があります")

  // 未保存のまま症例一覧へ移ろうとすると確かめる。残れば入力はそのまま
  await page.getByRole("link", { name: "症例", exact: true }).click()
  await expect(page.getByRole("dialog", { name: "保存していない入力があります" })).toBeVisible()
  await page.getByRole("button", { name: "この画面に残る" }).click()
  await expect(page).toHaveURL(new RegExp(`${s.form_path}$`))
  await expect(page.getByRole("radio", { name: "はい" })).toBeChecked()

  // 保存すると確認なしで移れる
  await page.getByTestId("form-save").click()
  await expect(page.getByText("フォームを保存しました。")).toBeVisible()
  await expect(page.getByTestId("form-dirty")).toHaveCount(0)
  await page.getByRole("link", { name: "症例", exact: true }).click()
  await expect(page.getByRole("heading", { name: `${s.study} 症例一覧` })).toBeVisible()
})

test("同じ Visit の次のフォームへのリンクで移り、自動計算の項目は読むだけの欄に濃い字で出す（2026-12-13）", async ({ page }) => {
  const s = state()
  await page.goto(s.form_path) // SCR の IE（SCR は IC・DM・IE・VS・ECOG）
  await page.getByTestId("form-next").click()
  await expect(page).toHaveURL(new RegExp(`${s.form_path.replace(/IE$/, "VS")}$`))
  await expect(page.getByRole("heading", { name: "バイタルサイン" })).toBeVisible()
  await page.getByTestId("form-next").click() // VS → ECOG（Visit の最後）
  await expect(page).toHaveURL(/forms\/ECOG$/)
  await expect(page.getByTestId("form-next")).toHaveCount(0)

  await page.goto(s.form_path.replace(/IE$/, "DM")) // 年齢（AGE）は自動計算
  const age = page.locator('input[data-derived="true"]').first()
  await expect(age).toBeVisible()
  await expect(age).toBeEnabled()
  await expect(age).not.toBeEditable()
  expect(await age.evaluate((el) => getComputedStyle(el).fontWeight)).toBe("600")
  expect(await age.evaluate((el) => getComputedStyle(el).opacity)).toBe("1")
})

test("一時保存の間は変更の理由を求めず、入力完了にした後に保存済みの値を変えるときは理由を求め、理由がなければ項目の直下に誤りを示す（URS-DAT-003、DS-05 決定 13）", async ({
  page,
}) => {
  const s = state()
  await page.goto(s.form_path)
  await page.getByRole("radio", { name: "いいえ" }).check()
  await expect(page.getByTestId("IE_MAIN.1.IEYN-reason")).toHaveCount(0) // 一度も入力完了にしていないフォームは理由が要らない
  await page.getByRole("radio", { name: "はい" }).check()
  await page.getByTestId("form-complete").click()
  const confirm = page.getByTestId("form-complete-confirm")
  const saved = page.getByText("フォームを保存しました。")
  await expect(saved.or(confirm)).toBeVisible()
  if (await confirm.isVisible()) await confirm.click()
  await expect(saved).toBeVisible()
  await expect(page.getByTestId("form-complete")).toHaveCount(0)

  await page.getByRole("radio", { name: "いいえ" }).check()
  await expect(page.getByTestId("IE_MAIN.1.IEYN-reason")).toBeVisible()
  // 入力完了のフォームの修正は「一時保存」でなく「入力完了」で、入力完了のまま保存する（2026-12-15 のユーザーの決定）
  await expect(page.getByTestId("form-save")).toHaveCount(0)
  await page.getByTestId("form-save-complete").click()
  await expect(page.getByTestId("form-error")).toBeVisible()
  await page.getByTestId("IE_MAIN.1.IEYN-reason").fill("確認の誤り")
  await page.getByTestId("form-save-complete").click()
  await expect(page.getByText("修正を保存しました（入力完了のまま）。")).toBeVisible()
})

test("フォームのない Visit は、確かめの窓の後に閉じて開く前に戻せる（理由なし。DS-05 7.1）", async ({ page }) => {
  const s = state()
  await page.goto(s.subject_path)
  const w4 = page.getByTestId("event-W4")
  await expect(w4.getByText("開いていません")).toBeVisible()
  await expect(page.getByTestId("close-event-SCR-1")).toHaveCount(0) // フォームを作った Visit には出さない
  await expect(page.getByTestId("close-event-LOG-1")).toHaveCount(0) // 登録で自動で開く随時記録にも出さない
  await w4.getByRole("button", { name: "Visit を開く" }).click()
  await expect(page.getByText("Visit を開きました。")).toBeVisible()
  await w4.getByTestId("close-event-W4-1").click()
  await expect(page.getByTestId("close-event-body")).toContainText("「4 週目」を閉じて、開く前に戻します。")
  await page.getByTestId("close-event-ok").click()
  await expect(page.getByText("「4 週目」を閉じて、開く前に戻しました。")).toBeVisible()
  await expect(w4.getByText("開いていません")).toBeVisible()
  await expect(w4.getByTestId("close-event-W4-1")).toHaveCount(0)
})

test("観察終了のフォームを入力完了にすると、症例は完了になり観察終了日が入る（完了は画面の選択肢に出さない。DS-05 4.2）", async ({ page }) => {
  const s = state()
  const today = new Date().toLocaleDateString("sv-SE", { timeZone: "Asia/Tokyo" }) // 施設の時刻帯の今日（YYYY-MM-DD）
  await page.goto(s.end_subject_path)
  await expect(page.getByTestId("subject-status")).toHaveText("組み入れ")
  await expect(page.getByTestId("subject-consent-date")).toContainText(today) // 同意取得のフォーム（IC）の値
  await expect(page.getByTestId("subject-consent-date")).toContainText("同意取得（IC）のフォームから")
  await expect(page.getByTestId("status-observation-hint")).toContainText("観察終了（DSEOS）のフォームを入力完了にすると")
  const eos = page.getByTestId("event-EOS")
  await eos.getByRole("button", { name: "Visit を開く" }).click()
  await expect(page.getByText("Visit を開きました。")).toBeVisible()
  await eos.getByRole("link", { name: "観察終了" }).click()
  await page.getByTestId("DSEOS_MAIN.1.DSSTDAT").fill(today)
  await page.getByTestId("DSEOS_MAIN.1.DSSTDAT").press("Tab")
  await page.getByRole("radio", { name: "規定の観察を完了" }).check()
  await page.getByTestId("form-complete").click()
  await expect(page.getByText("フォームを保存しました。")).toBeVisible()
  await page.goto(s.end_subject_path)
  await expect(page.getByTestId("subject-status")).toHaveText("完了")
  await expect(page.getByTestId("subject-ended-on")).toContainText(today)
})

test("無操作の時間切れの前に予告し、延長できる（URS-DAT-005）", async ({ page }) => {
  const s = state()
  await page.clock.install()
  await page.goto(s.subject_path)
  await expect(page.getByText(`症例 ${s.first_subject}`)).toBeVisible()
  await page.clock.fastForward("25:01")
  await expect(page.getByText("まもなく自動でログアウトします")).toBeVisible()
  await page.getByRole("button", { name: "延長する" }).click()
  await expect(page.getByText("まもなく自動でログアウトします")).toBeHidden()
})
