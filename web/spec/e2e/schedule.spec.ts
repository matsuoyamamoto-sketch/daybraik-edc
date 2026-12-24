// Visit の予定の通しのテスト（DS-05 決定 14・7.2）: 症例一覧のセルの印（日付はマウスを載せたときだけ）と、症例の詳細の予定の行
import { readFileSync } from "node:fs"
import { expect, test } from "@playwright/test"

type State = {
  cookie: { name: string; value: string }
  subjects_path: string
  schedule_subject: string
  schedule_subject_path: string
  schedule_eot: string
}

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

// 起点（Day 1）から day 日目の日付（Day 0 はない）
const dayOf = (anchor: string, day: number) => {
  const d = new Date(`${anchor}T00:00:00Z`)
  d.setUTCDate(d.getUTCDate() + day - 1)
  return d.toISOString().slice(0, 10)
}

test.beforeEach(async ({ context, baseURL }) => {
  const { cookie } = state()
  const domain = new URL(baseURL!).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
})

test("症例一覧: 開いていない Visit のセルに予定の印だけを出し、日付はマウスを載せたときに出す。表の幅は変えない", async ({ page }) => {
  const s = state()
  await page.goto(s.subjects_path)
  const row = page.getByTestId("subject-grid").getByRole("row").filter({ hasText: s.schedule_subject })
  await expect(row).toBeVisible()
  const fu = page.getByTestId(`schedule-${s.schedule_subject}-FU`)
  await expect(fu).toHaveText("期限切れ")
  await expect(page.getByTestId(`schedule-${s.schedule_subject}-W4`)).toHaveText("予定日未定") // 割り付けていない
  await expect(page.getByTestId(`schedule-${s.schedule_subject}-EOT`)).toHaveCount(0) // ウィンドウのない Visit には出さない
  await expect(row.getByText(dayOf(s.schedule_eot, 85))).toHaveCount(0) // 日付はセルに出さない
  await fu.hover()
  // 予定日（許容範囲）と入力期限は 2 行の箇条書き（2026-12-15 のユーザーの指示）
  const tip = page.getByRole("tooltip")
  await expect(tip.getByRole("listitem")).toHaveText([
    `予定日 ${dayOf(s.schedule_eot, 85)}（許容範囲 ${dayOf(s.schedule_eot, 71)}〜${dayOf(s.schedule_eot, 99)}）`,
    `入力期限 ${dayOf(s.schedule_eot, 113)}`,
  ])
  const [first, second] = await tip.getByRole("listitem").evaluateAll((els) => els.map((el) => el.getBoundingClientRect().top))
  expect(second).toBeGreaterThan(first) // 別の行
  await page.screenshot({ path: "tmp/e2e/schedule_tooltip.png" })
  // 印のある列も、印のない列と同じ幅の決め方（バッジはセルの幅いっぱい・文字を切らない）
  const cut = await row.evaluate((tr) =>
    [...tr.querySelectorAll<HTMLElement>(".mantine-Badge-label")].filter((l) => l.scrollWidth > l.clientWidth + 1).map((l) => l.textContent),
  )
  expect(cut).toEqual([])
  // 印だけのセルは状態のバッジと同じ高さ（2026-12-15 のユーザーの指示）
  const status = await row.getByRole("cell").nth(2).locator(".mantine-Badge-root").boundingBox() // 選択・症例番号・状態の列
  const mark = await fu.boundingBox()
  expect(Math.abs(mark!.height - status!.height)).toBeLessThanOrEqual(1)
  // バッジが 1 つのセルも 2 つ（状態と印）のセルも同じ高さで、1 つのときは真ん中（2026-12-15 のユーザーの指示）
  const cells = await page.getByTestId("subject-grid").evaluate((grid) =>
    [...grid.querySelectorAll<HTMLElement>(".edc-grid-badges")].map((stack) => {
      const box = stack.getBoundingClientRect()
      const badges = [...stack.querySelectorAll<HTMLElement>(".mantine-Badge-root")].map((b) => b.getBoundingClientRect())
      const mid = badges.length === 1 ? Math.abs(badges[0].top + badges[0].height / 2 - (box.top + box.height / 2)) : 0
      return { height: box.height, count: badges.length, mid }
    }),
  )
  expect(cells.some((c) => c.count === 2)).toBe(true)
  expect(Math.max(...cells.map((c) => c.height)) - Math.min(...cells.map((c) => c.height))).toBeLessThanOrEqual(1)
  expect(Math.max(...cells.map((c) => c.mid))).toBeLessThanOrEqual(1)
})

test("症例の詳細: 開いていない Visit に予定日・許容範囲・入力期限と印、起点の日がなければ何が決まると出るかを示す", async ({ page }) => {
  const s = state()
  await page.goto(s.schedule_subject_path)
  await expect(page.getByTestId("schedule-line-FU-1").getByRole("listitem")).toHaveText([
    `予定日 ${dayOf(s.schedule_eot, 85)}（許容範囲 ${dayOf(s.schedule_eot, 71)}〜${dayOf(s.schedule_eot, 99)}）`,
    `入力期限 ${dayOf(s.schedule_eot, 113)}`,
  ])
  await page.getByTestId("event-FU").screenshot({ path: "tmp/e2e/schedule_line.png" })
  await expect(page.getByTestId("schedule-FU-1")).toHaveText("期限切れ")
  // 日付は印の下に出し、印の文字を切らない（2026-12-15 のユーザーの指示）
  const badge = await page.getByTestId("schedule-FU-1").boundingBox()
  const firstLine = await page.getByTestId("schedule-line-FU-1").getByRole("listitem").first().boundingBox()
  expect(firstLine!.y).toBeGreaterThanOrEqual(badge!.y + badge!.height - 1)
  const cut = await page
    .getByTestId("schedule-FU-1")
    .evaluate((b) => [...b.querySelectorAll<HTMLElement>(".mantine-Badge-label")].some((l) => l.scrollWidth > l.clientWidth + 1))
  expect(cut).toBe(false)
  await expect(page.getByTestId("schedule-line-W4-1")).toContainText("割付日が決まると予定が出ます")
  await expect(page.getByTestId("schedule-W4-1")).toHaveText("予定日未定")
  await expect(page.getByTestId("schedule-line-EOT-1")).toHaveCount(0)
})
