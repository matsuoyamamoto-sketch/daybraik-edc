// 症例一覧・症例の詳細（pages/Subjects）を jsdom で描画する: Visit の状態のバッジ、登録のボタン、Visit を開く送信、
// 終了後の確認（errors.confirm_after_end）のモーダル、Visit を閉じて戻す（確かめてから DELETE）
import { MantineProvider } from "@mantine/core"
import { DatesProvider } from "@mantine/dates"
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"
import type { SubjectShowProps, SubjectsIndexProps } from "@/types/data_capture"
import { subjectReview } from "./reviewFixtures"

const { post, del, pageProps } = vi.hoisted(() => ({
  post: vi.fn(),
  del: vi.fn(),
  pageProps: { messages: {} as Record<string, unknown>, errors: {} as Record<string, string> },
}))

vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: pageProps }),
  router: { post, delete: del, on: () => () => undefined, visit: vi.fn(), get: vi.fn() },
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}))

import SubjectShow from "@/pages/Subjects/Show"
import SubjectsIndex from "@/pages/Subjects/Index"

const wrap = (node: ReactNode) =>
  render(
    <MantineProvider env="test">
      <DatesProvider settings={{ locale: "ja" }}>{node}</DatesProvider>
    </MantineProvider>,
  )

const site = { id: 5, site_code: "11", name: "架空病院", status: "enrolling" }

beforeEach(() => {
  post.mockClear()
  del.mockClear()
  pageProps.errors = {}
  pageProps.messages = {}
})

describe("症例一覧", () => {
  const props: SubjectsIndexProps = {
    study: { id: 1, oid: "EX-001", name: "架空試験" },
    version: "u1",
    filters: {},
    statuses: [{ value: "screening", label: "スクリーニング中" }],
    sites: [site],
    register_sites: [site],
    events: [
      { oid: "SCR", name: "スクリーニング", type: "scheduled" },
      { oid: "W4", name: "4 週", type: "scheduled" },
    ],
    grid: {
      total: 1,
      page: 1,
      per_page: 50,
      signatures: false,
      subjects: [
        {
          id: 2, subject_no: "11-001", status: "screening", site_code: "11", registered_site_code: null, enrolled_on: "2026-12-07",
          withdrawn: false, is_test: false, open_queries: 0, signature: null,
          visits: { SCR: { status: "partial", repeats: 1, counts: { complete: 1, missing: 4 } } },
          schedule: {},
        },
      ],
    },
  }

  it("開いた Visit は状態のバッジ、開いていない Visit は「-」。登録のボタンを出す", () => {
    wrap(<SubjectsIndex {...props} />)
    const row = screen.getByRole("row", { name: /11-001/ })
    const cells = within(row).getAllByRole("cell")
    expect(cells[3].textContent).toBe("visit_status.partial")
    expect(cells[4].textContent).toBe("common.none")
    expect(screen.getByRole("button", { name: "subjects.index.register" })).toBeTruthy()
  })

  it("Visit の予定の印（DS-05 7.2）: 開いていない Visit は印だけ、開いた Visit は状態のバッジの下に印。日付はマウスを載せたときに出す", () => {
    pageProps.messages = { schedule: { target: "予定日 %{target}（許容範囲 %{start}〜%{end}）", due: "入力期限 %{due}" } }
    const slot = (event_oid: string, status: "soon" | "awaiting", opened: boolean) => ({
      event_oid, repeat_no: 1, opened, status, anchor: "SYS.RANDDT", anchor_label: "割付日",
      target_on: "2027-02-07", start_on: "2027-02-04", end_on: "2027-02-10", due_on: "2027-02-24",
    })
    const subject = { ...props.grid!.subjects[0], schedule: { SCR: slot("SCR", "awaiting", true), W4: slot("W4", "soon", false) } }
    wrap(<SubjectsIndex {...props} grid={{ ...props.grid!, subjects: [subject] }} />)
    const cells = within(screen.getByRole("row", { name: /11-001/ })).getAllByRole("cell")
    expect(cells[3].textContent).toBe("visit_status.partialschedule.status.awaiting")
    expect(cells[4].textContent).toBe("schedule.status.soon") // 「-」は出さない
    expect(screen.getByTestId("schedule-11-001-W4").textContent).toBe("schedule.status.soon")
    // 印だけのセルは状態のバッジと同じ大きさ（md）、状態のバッジの下の印は小さく（xs）（2026-12-15 のユーザーの指示）
    expect(screen.getByTestId("schedule-11-001-W4").getAttribute("data-size")).toBe("md")
    expect(screen.getByTestId("schedule-11-001-SCR").getAttribute("data-size")).toBe("xs")
    // 状態と印の 2 つのセルは状態のバッジも小さく（xs）。セルの高さは小さいバッジ 2 つ分にそろえ、1 つなら真ん中（2026-12-15 のユーザーの指示）
    const sizes = (cell: HTMLElement) => [...cell.querySelectorAll(".mantine-Badge-root")].map((b) => b.getAttribute("data-size"))
    expect(sizes(cells[3])).toEqual(["xs", "xs"])
    expect(sizes(cells[4])).toEqual(["md"])
    for (const cell of [cells[3], cells[4]]) {
      const style = cell.querySelector<HTMLElement>(".edc-grid-badges")!.getAttribute("style") ?? ""
      expect(style).toContain("--stack-justify: center")
      expect(style).toMatch(/min-height: calc\((2rem \+ 2px|2px \+ 2rem)\)/)
    }
  })

  it("状態のバッジだけのセルは大きいまま（md）", () => {
    wrap(<SubjectsIndex {...props} />)
    const cells = within(screen.getByRole("row", { name: /11-001/ })).getAllByRole("cell")
    expect([...cells[3].querySelectorAll(".mantine-Badge-root")].map((b) => b.getAttribute("data-size"))).toEqual(["md"])
  })

  it("入力するフォームのない割付の Visit（DS-05 9 章）: 割付の前は「割付待ち」、吹き出しはフォームがないこと。凡例はあるときだけ", async () => {
    const base = props.grid!.subjects[0]
    wrap(<SubjectsIndex {...props} />)
    expect(screen.queryByText("visit_status.rand_wait")).toBeNull() // この頁になければ凡例にも出さない
    const waiting = { ...base, visits: { ...base.visits, W4: { status: "rand_wait" as const, repeats: 1, counts: {} } } }
    wrap(<SubjectsIndex {...props} grid={{ ...props.grid!, subjects: [waiting] }} />)
    const cells = within(screen.getAllByRole("row", { name: /11-001/ }).at(-1)!).getAllByRole("cell")
    expect(cells[4].textContent).toBe("visit_status.rand_wait")
    expect(screen.getAllByText("visit_status.rand_wait")).toHaveLength(2) // 凡例とセル
    const badge = within(cells[4]).getByText("visit_status.rand_wait").closest(".mantine-Badge-root") as HTMLElement
    expect(badge.getAttribute("style")).toContain("violet") // 割付待ちの色
    fireEvent.pointerEnter(badge)
    fireEvent.mouseEnter(badge)
    expect(await screen.findByText("subjects.index.no_forms")).toBeTruthy()
  })

  it("未入力と予定日未定は塗りなしの灰色の枠と字（段階 24-3）。入力中などは淡い色のまま。凡例も同じ。Visit の見出しは OID の下に名前", () => {
    const slot = { event_oid: "W4", repeat_no: 1, opened: false, status: "undetermined" as const, anchor: "SYS.RANDDT", anchor_label: "割付日",
      target_on: null, start_on: null, end_on: null, due_on: null }
    const base = props.grid!.subjects[0]
    const subject = { ...base, visits: { ...base.visits, SCR: { status: "empty" as const, repeats: 1, counts: { missing: 4 } } }, schedule: { W4: slot } }
    const other = { ...base, id: 3, subject_no: "11-002" }
    wrap(<SubjectsIndex {...props} grid={{ ...props.grid!, total: 2, subjects: [subject, other] }} />)
    const variant = (el: HTMLElement | null) => el?.closest(".mantine-Badge-root")?.getAttribute("data-variant")
    const cells = within(screen.getByRole("row", { name: /11-001/ })).getAllByRole("cell")
    expect(variant(within(cells[3]).getByText("visit_status.empty"))).toBe("outline")
    expect(variant(screen.getByTestId("schedule-11-001-W4"))).toBe("outline")
    const otherCells = within(screen.getByRole("row", { name: /11-002/ })).getAllByRole("cell")
    expect(variant(within(otherCells[3]).getByText("visit_status.partial"))).toBe("light")
    // 凡例: 未入力だけ枠、ほかは淡い色
    const legend = screen.getByText("subjects.index.legend").parentElement as HTMLElement
    expect(variant(within(legend).getByText("visit_status.empty"))).toBe("outline")
    expect(variant(within(legend).getByText("visit_status.complete"))).toBe("light")
    // 見出し: OID と、その下に Visit の名前
    expect(screen.getByRole("columnheader", { name: /W4/ }).textContent).toBe("W44 週")
    expect(screen.getByTestId("grid-event-name-SCR").textContent).toBe("スクリーニング")
  })

  it("症例番号は他の画面と同じリンク（Anchor）。0 件はほかの一覧と同じ表示で、絞り込んでいるときだけ「絞り込みを解除」を出す（段階 24-4）", async () => {
    const { router } = await import("@inertiajs/react")
    const view = wrap(<SubjectsIndex {...props} />)
    const link = screen.getByRole("link", { name: "11-001" })
    expect(link.className).toContain("mantine-Anchor-root")
    expect(link.getAttribute("href")).toBe("/studies/1/subjects/2")
    view.unmount()

    const empty = { ...props.grid!, total: 0, subjects: [] }
    wrap(<SubjectsIndex {...props} grid={empty} />)
    expect(screen.getByTestId("subjects-empty").textContent).toContain("subjects.index.empty")
    expect(screen.queryByTestId("subjects-clear-filters")).toBeNull() // 絞り込んでいなければ出さない
    cleanup()

    wrap(<SubjectsIndex {...props} filters={{ q: "99-" }} grid={empty} />)
    fireEvent.click(screen.getByTestId("subjects-clear-filters"))
    expect(vi.mocked(router.get)).toHaveBeenLastCalledWith("/studies/1/subjects", {}, { preserveState: true })
  })

  it("UAT 版がなければ表も登録のボタンも出さない", () => {
    wrap(<SubjectsIndex {...props} version={null} grid={null} />)
    expect(screen.getByText("subjects.index.no_version")).toBeTruthy()
    expect(screen.queryByRole("button", { name: "subjects.index.register" })).toBeNull()
  })
})

describe("症例の詳細", () => {
  const props: SubjectShowProps = {
    study: { id: 1, oid: "EX-001" },
    reauth: { first: false },
    randomizations: [],
    subject: {
      id: 2, subject_no: "11-001", status: "screen_failed", is_test: false, lock_version: 3, site, registered_site: null,
      enrolled_on: "2026-12-07", eligibility_confirmed_on: null, randomized_on: null, treatment_ended_on: null, ended_on: "2026-12-07",
      consent_withdrawn_on: null,
      withdrawal_data_use: null, ended: true, transitions: ["screening"], status_changed_at: null,
    },
    dates: { consent: null, treatment_form: null, observation_form: null },
    events: [
      { oid: "W4", name: "4 週", type: "scheduled", repeating: false, max_repeats: null, retired: false, after_end: true, can_open: true, schedule: [], instances: [] },
    ],
    can: { entry: true, transfer: false },
    transfer: { from: site, targets: [] },
    registration: "after_consent",
    review: subjectReview(),
  }

  it("Visit を開く送信をし、サーバが終了後の確認を求めたらモーダルで確かめてから送り直す", () => {
    const view = wrap(<SubjectShow {...props} />)
    fireEvent.click(screen.getByRole("button", { name: "subject.events.open" }))
    expect(post).toHaveBeenLastCalledWith("/studies/1/subjects/2/events", { event_oid: "W4", confirm_after_end: false }, expect.anything())

    pageProps.errors = { base: "症例は終了しています。", confirm_after_end: "true" }
    view.rerender(
      <MantineProvider env="test">
        <DatesProvider settings={{ locale: "ja" }}>
          <SubjectShow {...props} />
        </DatesProvider>
      </MantineProvider>,
    )
    fireEvent.click(screen.getByRole("button", { name: "subject.events.confirm_ok" }))
    expect(post).toHaveBeenLastCalledWith("/studies/1/subjects/2/events", { event_oid: "W4", confirm_after_end: true }, expect.anything())
  })

  it("症例の情報に同意取得日（CRF の値。入力中の印）・治療終了日・観察終了日とどのフォームから入るかを出し、状態のカードに案内を出す（DS-05 4.2）", () => {
    pageProps.messages = {
      subject: {
        dates: { from_form: "%{form}のフォームから", in_progress: "%{value}（入力中）", not_entered: "未入力" },
        status: { treatment_hint: "治療終了は%{form}", observation_hint: "完了・中止は%{form}" },
      },
    }
    const subject = { ...props.subject, status: "treatment_ended", ended: false, ended_on: null, treatment_ended_on: "2026-12-10", transitions: [] }
    const dates: SubjectShowProps["dates"] = {
      consent: { ref: "IC.DSSTDAT", form: "同意取得（IC）", value: "2026-12-01", complete: false },
      treatment_form: "治療終了（DSEOT）",
      observation_form: "観察終了（DSEOS）",
    }
    const view = wrap(<SubjectShow {...props} subject={subject} dates={dates} />)
    expect(screen.getByTestId("subject-consent-date").textContent).toContain("2026-12-01（入力中）同意取得（IC）のフォームから")
    // 日付の流れ（段階 24-3）: 同意 → 登録 → 適格性 → 割付 → 治療終了 → 観察終了。入った日は done、入力中の値は partial、まだは none。
    // 間の線は次の日が入っていれば濃い（data-next）
    const flow = screen.getByTestId("subject-date-flow")
    const steps = [...flow.querySelectorAll("li")]
    expect(steps.map((li) => li.getAttribute("data-state"))).toEqual(["partial", "done", "none", "none", "done", "none"])
    expect(steps.map((li) => li.getAttribute("data-next"))).toEqual(["done", "none", "none", "done", "none", null])
    expect(steps[1].textContent).toBe("subject.enrolled_on2026-12-07")
    expect(steps[2].textContent).toBe("subject.eligibility_confirmed_on-")
    expect(flow.contains(screen.getByTestId("subject-consent-withdrawn-on"))).toBe(false) // 撤回日は流れの外
    expect(screen.getByTestId("subject-treatment-ended-on").textContent).toContain("2026-12-10治療終了（DSEOT）のフォームから")
    expect(screen.getByTestId("subject-ended-on").textContent).toContain("観察終了（DSEOS）のフォームから")
    expect(screen.getByTestId("status-treatment-hint").textContent).toBe("治療終了は治療終了（DSEOT）")
    expect(screen.getByTestId("status-observation-hint").textContent).toBe("完了・中止は観察終了（DSEOS）")

    view.rerender(
      <MantineProvider env="test">
        <SubjectShow {...props} dates={{ consent: { ...dates.consent!, value: null }, treatment_form: null, observation_form: null }} />
      </MantineProvider>,
    )
    expect(screen.getByTestId("subject-consent-date").textContent).toContain("未入力")
    expect(screen.queryByTestId("subject-treatment-ended-on")).toBeNull()
    expect(screen.getByTestId("subject-date-flow").querySelectorAll("li")).toHaveLength(5) // 治療終了の日もフォームもなければ出さない
    expect(screen.queryByTestId("status-treatment-hint")).toBeNull()
  })

  it("まだ開いていない Visit のカードは破線の枠と薄い地、開いた Visit は前のまま。状態の変更は「管理の操作」の見出しの下（段階 24-3）", () => {
    const opened = { ...props.events[0], oid: "SCR", name: "スクリーニング", instances: [{ id: 9, repeat_no: 1, opened_at: "2026-12-14T00:00:00Z", can_close: false, after_end_confirmed: false, forms: [] }] }
    wrap(<SubjectShow {...props} events={[opened, props.events[0]]} />)
    const unopened = screen.getByTestId("event-W4")
    expect(unopened.getAttribute("data-unopened")).toBe("true")
    expect(unopened.getAttribute("style")).toContain("dashed")
    expect(screen.getByTestId("event-SCR").getAttribute("data-unopened")).toBeNull()
    expect(screen.getByTestId("event-SCR").getAttribute("style") ?? "").not.toContain("dashed")
    expect(screen.getByRole("heading", { name: "subject.admin_title" })).toBeTruthy()
  })

  it("状態の変更も施設の移動もできなければ「管理の操作」の見出しを出さない。閲覧だけの知らせは入力画面と同じメモ（お知らせではない。段階 24-4）", () => {
    wrap(<SubjectShow {...props} can={{ entry: false, transfer: false }} />)
    expect(screen.queryByRole("heading", { name: "subject.admin_title" })).toBeNull()
    const note = screen.getByTestId("subject-read-only")
    expect(note.textContent).toContain("subject.read_only")
    expect(note.closest('[role="alert"]')).toBeNull()
  })

  it("閉じて戻すは、フォームのない最後の回（can_close）にだけ出し、確かめの窓で Visit の名前を見せてから DELETE を送る（DS-05 7.1）", () => {
    pageProps.messages = { subject: { events: { repeat_label: "%{name}（第 %{n} 回）", close_body: "「%{name}」を閉じます" } } }
    const forms = [{ oid: "FUP", name: "追跡", status: "missing", retired: false, href: "/f" }]
    const instance = { opened_at: "2026-12-14T00:00:00Z", after_end_confirmed: false, forms }
    const events: SubjectShowProps["events"] = [
      { oid: "FU", name: "追跡調査", type: "follow_up", repeating: true, max_repeats: null, retired: false, after_end: false, can_open: true,
        schedule: [], instances: [{ id: 31, repeat_no: 1, can_close: false, ...instance }, { id: 32, repeat_no: 2, can_close: true, ...instance }] },
      { oid: "W4", name: "4 週", type: "scheduled", repeating: false, max_repeats: null, retired: false, after_end: false, can_open: false,
        schedule: [], instances: [{ id: 41, repeat_no: 1, can_close: true, ...instance }] },
    ]
    const view = wrap(<SubjectShow {...props} events={events} />)
    expect(screen.queryByTestId("close-event-FU-1")).toBeNull()
    fireEvent.click(screen.getByTestId("close-event-FU-2"))
    expect(screen.getByTestId("close-event-body").textContent).toBe("「追跡調査（第 2 回）」を閉じます")
    expect(del).not.toHaveBeenCalled() // 確かめるまでは送らない
    fireEvent.click(screen.getByTestId("close-event-ok"))
    expect(del).toHaveBeenLastCalledWith("/studies/1/subjects/2/events/32", expect.anything())

    fireEvent.click(screen.getByTestId("close-event-W4-1"))
    expect(screen.getByTestId("close-event-body").textContent).toBe("「4 週」を閉じます") // 繰り返しでなければ回を付けない

    // 入力できない人（閲覧だけ・フリーズ中）には出さない
    view.unmount()
    wrap(<SubjectShow {...props} events={events} can={{ entry: false, transfer: false }} />)
    expect(screen.queryByTestId("close-event-FU-2")).toBeNull()
    expect(screen.queryByTestId("close-event-W4-1")).toBeNull()
  })

  it("行ごとに入力完了にするフォーム（log の Visit。DS-05 決定 12）は、状態のバッジの横に行の数（完了・入力中）を出す。行がなければ出さない", () => {
    pageProps.messages = { subject: { events: { row_counts: "完了 %{complete}・入力中 %{in_progress}" } } }
    const forms = [
      { oid: "AE", name: "有害事象", status: "in_progress", retired: false, href: "/ae", row_counts: { complete: 2, in_progress: 1 } },
      { oid: "CM", name: "併用薬", status: "missing", retired: false, href: "/cm", row_counts: { complete: 0, in_progress: 0 } },
      { oid: "VS", name: "バイタル", status: "complete", retired: false, href: "/vs", row_counts: null },
    ]
    const events: SubjectShowProps["events"] = [
      { oid: "LOG", name: "随時記録", type: "log", repeating: false, max_repeats: null, retired: false, after_end: false, can_open: false,
        schedule: [], instances: [{ id: 51, repeat_no: 1, can_close: false, opened_at: "2026-12-14T00:00:00Z", after_end_confirmed: false, forms }] },
    ]
    wrap(<SubjectShow {...props} events={events} />)
    expect(screen.getByTestId("row-counts-51-AE").textContent).toBe("完了 2・入力中 1")
    expect(screen.queryByTestId("row-counts-51-CM")).toBeNull()
    expect(screen.queryByTestId("row-counts-51-VS")).toBeNull()
  })

  it("Visit の予定（DS-05 7.2）: 開いていない Visit・開いた回・次の回に予定日・許容範囲・入力期限と印。起点の日がなければ何を入れるかを出す", () => {
    pageProps.messages = {
      schedule: {
        target: "予定日 %{target}（許容範囲 %{start}〜%{end}）",
        due: "入力期限 %{due}",
        hint_item: "「%{anchor}」を入れると予定が出ます",
        hint_system: "%{anchor}が決まると予定が出ます",
        next: "次の回（第 %{n} 回）",
      },
    }
    type Slot = SubjectShowProps["events"][number]["schedule"][number]
    const dated = (over: Partial<Slot>): Slot => ({
      event_oid: "W4", repeat_no: 1, opened: false, status: "soon", anchor: "SYS.RANDDT", anchor_label: "割付日",
      target_on: "2027-02-07", start_on: "2027-02-04", end_on: "2027-02-10", due_on: "2027-02-24", ...over,
    })
    const blank = (over: Partial<Slot>): Slot => dated({ status: "undetermined", target_on: null, start_on: null, end_on: null, due_on: null, ...over })
    const forms = [{ oid: "SURV", name: "生存", status: "complete", retired: false, href: "/s" }]
    const events: SubjectShowProps["events"] = [
      { oid: "W4", name: "4 週", type: "scheduled", repeating: false, max_repeats: null, retired: false, after_end: false, can_open: true,
        schedule: [dated({})], instances: [] },
      { oid: "W8", name: "8 週", type: "scheduled", repeating: false, max_repeats: null, retired: false, after_end: false, can_open: true,
        schedule: [blank({ event_oid: "W8" })], instances: [] },
      { oid: "FU", name: "追跡調査", type: "follow_up", repeating: true, max_repeats: null, retired: false, after_end: false, can_open: true,
        schedule: [dated({ event_oid: "FU", opened: true, status: "done" }),
                   blank({ event_oid: "FU", repeat_no: 2, anchor: "DSEOT.DSSTDAT", anchor_label: "治療終了日" })],
        instances: [{ id: 61, repeat_no: 1, can_close: false, opened_at: "2026-12-14T00:00:00Z", after_end_confirmed: false, forms }] },
    ]
    wrap(<SubjectShow {...props} events={events} />)
    // 予定日（許容範囲）と入力期限は 2 行の箇条書き（2026-12-15 のユーザーの指示）
    const lines = (testId: string) => within(screen.getByTestId(testId)).getAllByRole("listitem").map((li) => li.textContent)
    expect(screen.getByTestId("schedule-line-W4-1").textContent).toBe("schedule.status.soon予定日 2027-02-07（許容範囲 2027-02-04〜2027-02-10）入力期限 2027-02-24")
    expect(lines("schedule-line-W4-1")).toEqual(["予定日 2027-02-07（許容範囲 2027-02-04〜2027-02-10）", "入力期限 2027-02-24"])
    expect(within(screen.getByTestId("schedule-line-W8-1")).queryAllByRole("listitem")).toEqual([]) // 起点の日がなければ 1 行の文
    expect(screen.getByTestId("schedule-line-W8-1").textContent).toBe("schedule.status.undetermined割付日が決まると予定が出ます")
    // 入力完了の回は印を出さず日付だけ。次の回は「次の回（第 n 回）」と、項目の起点なら項目の名前
    expect(lines("schedule-line-FU-1")).toEqual(["予定日 2027-02-07（許容範囲 2027-02-04〜2027-02-10）", "入力期限 2027-02-24"])
    expect(screen.queryByTestId("schedule-FU-1")).toBeNull()
    expect(screen.getByTestId("schedule-line-FU-2").textContent).toBe("次の回（第 2 回）schedule.status.undetermined「治療終了日」を入れると予定が出ます")
    // 印（と「次の回」）の行に日付を並べず、日付はその下に出す（印の文字が切れないように。2026-12-15 のユーザーの指示）
    const head = screen.getByTestId("schedule-head-W4-1")
    expect(head.textContent).toBe("schedule.status.soon")
    expect(within(head).queryAllByRole("listitem")).toEqual([])
    expect(screen.getByTestId("schedule-head-FU-2").textContent).toBe("次の回（第 2 回）schedule.status.undetermined")
    expect(screen.queryByTestId("schedule-head-FU-1")).toBeNull() // 入力完了の回は日付だけ
  })

  it("入力するフォームのない回（割付の Visit。DS-05 9 章）は、そのことを出す。割付の Visit なら割付で完了になることも", () => {
    const events: SubjectShowProps["events"] = [
      { oid: "RAND", name: "登録・割付", type: "scheduled", repeating: false, max_repeats: null, retired: false, after_end: false, can_open: false,
        schedule: [], instances: [{ id: 71, repeat_no: 1, can_close: false, opened_at: "2026-12-14T00:00:00Z", after_end_confirmed: false, forms: [] }] },
    ]
    wrap(<SubjectShow {...props} events={events} />)
    expect(screen.getByTestId("no-forms-RAND-1").textContent).toBe("subject.events.no_forms")
  })

  it("施設の移動は、確認の窓で今の施設・移動先・理由を見せてから送る（申請・承認なし。DS-05 4.1）", () => {
    const other = { id: 9, site_code: "12", name: "架空第二病院", status: "enrolling" }
    wrap(<SubjectShow {...props} can={{ entry: true, transfer: true }} transfer={{ from: site, targets: [other] }} />)
    fireEvent.click(screen.getByRole("combobox", { name: "subject.transfer.to" }))
    fireEvent.click(screen.getByRole("option", { name: "12 架空第二病院" }))
    fireEvent.change(screen.getByLabelText("subject.transfer.reason"), { target: { value: "転居のため施設を移る" } })
    fireEvent.click(screen.getByRole("button", { name: "subject.transfer.submit" }))
    expect(post).not.toHaveBeenCalled() // 確かめるまでは送らない

    const confirm = within(screen.getByTestId("transfer-confirm"))
    expect(confirm.getByText("11-001")).toBeTruthy()
    expect(confirm.getByText("11 架空病院")).toBeTruthy()
    expect(confirm.getByText("12 架空第二病院")).toBeTruthy()
    expect(confirm.getByText("転居のため施設を移る")).toBeTruthy()
    fireEvent.click(confirm.getByRole("button", { name: "subject.transfer.confirm_ok" }))
    expect(post).toHaveBeenLastCalledWith(
      "/studies/1/subjects/2/transfer",
      { from_study_site_id: 5, to_study_site_id: 9, reason: "転居のため施設を移る" },
      expect.anything(),
    )
  })
})
