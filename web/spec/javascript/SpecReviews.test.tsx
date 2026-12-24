// 版の詳細の「AI の変更とレビュー」（DS-03 8.3。2026-12-12 のユーザーの選択でクエリの AI 下書きの画面と同じ形）を jsdom で描画する:
// 状態で絞った一覧（既定は未レビュー）、行を選ぶと右のパネル（「前」と今の表）、要素ごとのレビュー済みにする・差し戻す（理由 5 文字以上）、
// まとめてレビュー済みにする、前の改訂の差し戻しの記録、最新でない改訂・権限のない人には操作を出さない。
// Inertia はテストの代わりのものに置き換える（文言は messages が空なのでキーのまま出る）
import { MantineProvider } from "@mantine/core"
import { act, fireEvent, render, screen, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"

const { post } = vi.hoisted(() => ({ post: vi.fn() }))

vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: { messages: {}, errors: {} } }),
  router: { post, visit: vi.fn(), on: () => () => undefined },
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}))

import SpecAiChanges from "@/components/spec/SpecAiChanges"
import type { ElementList, ReviewRow, SpecReview } from "@/types/spec_view"

const row = (over: Partial<ReviewRow>): ReviewRow => ({
  key: "item:DM.AGE",
  group: "DM 患者背景",
  name: "AGE 年齢",
  kind: "項目",
  op: "change",
  op_label: "変更",
  changed: "r2 で demo.dm が MCP で変更",
  state: "unreviewed",
  state_label: "未レビュー",
  decided: null,
  comment: null,
  rejected_in: null,
  reverted: null,
  link: null,
  history: false,
  authors: "demo.dm",
  own: false,
  library_match: false,
  shape: "change",
  rows: [
    {
      attr: "自動計算",
      expression: true,
      before: { raw: "age(DM.BRTHDAT, IC.DSSTDAT)", text: "満年齢" },
      after: { raw: "age(DM.BRTHDAT, IC.DSSTDAT) + 1", text: "満年齢 + 1" },
    },
  ],
  all: [{ attr: "ラベル", expression: false, before: "-", after: "年齢" }],
  ...over,
})

const list: ElementList = {
  rows: [
    row({}),
    row({
      key: "check:EC.VS.004",
      group: "VS バイタルサイン",
      name: "EC.VS.004 体重のソフトレンジ",
      kind: "チェック",
      op: "add",
      op_label: "追加",
      shape: "add",
      own: true,
      rows: [{ attr: "条件", expression: false, before: "-", after: "VS.WEIGHT < 30 or VS.WEIGHT > 150" }],
    }),
    row({
      key: "item:VS.HEIGHT",
      group: "VS バイタルサイン",
      name: "HEIGHT 身長",
      state: "approved",
      state_label: "レビュー済み",
      decided: "demo.lead・2026-12-12 15:00",
      comment: "確認済み",
    }),
    row({
      key: "check:EC.AE.002",
      group: "AE 有害事象",
      name: "EC.AE.002 重篤の確認",
      kind: "チェック",
      op: "add",
      op_label: "追加",
      changed: "r1 で差し戻し",
      state: "rejected",
      state_label: "差し戻し",
      decided: "demo.lead・2026-12-12 14:00",
      comment: "プロトコルにない",
      rejected_in: "r1",
      reverted: "r2",
      link: "/versions/r1#elements",
      history: true,
      shape: "add",
    }),
  ],
  counts: { unreviewed: 2, approved: 1, rejected: 1 },
  human: [],
}

const review = (over: Partial<SpecReview> = {}): SpecReview => ({
  can_review: true,
  latest: true,
  latest_label: "r2",
  latest_url: "/versions/r2#elements",
  urls: { approve: "/review", reject: "/review/reject" },
  ...over,
})

const show = (p: { list?: ElementList; review?: SpecReview | null; openElement?: string | null } = {}) =>
  render(
    <MantineProvider env="test">
      <SpecAiChanges
        list={p.list ?? list}
        review={p.review === undefined ? review() : p.review}
        openElement={p.openElement ?? null}
        nextLabel="r3"
      />
    </MantineProvider>,
  )

const panel = () => screen.getByTestId("review-panel")
const click = (el: HTMLElement) => act(() => fireEvent.click(el))

beforeEach(() => post.mockClear())

describe("AI の変更とレビューの一覧", () => {
  it("最初は未レビューだけを出す", () => {
    show()
    expect(screen.getByTestId("ai-changes-count").textContent).toBe("study_build.ai_changes.count")
    expect(screen.getByTestId("ai-row-item:DM.AGE")).toBeTruthy()
    expect(screen.getByTestId("ai-row-check:EC.VS.004")).toBeTruthy()
    expect(screen.queryByTestId("ai-row-item:VS.HEIGHT")).toBeNull()
    expect(screen.queryByTestId("ai-history-check:EC.AE.002")).toBeNull()
  })

  it("行を選ぶと右のパネルに「前」と今の表を出し、レビュー済みにするとその要素だけを送る", () => {
    show()
    click(screen.getByTestId("ai-row-item:DM.AGE"))
    expect(panel().getAttribute("data-element")).toBe("item:DM.AGE")
    expect(within(panel()).getByText("満年齢 + 1")).toBeTruthy()
    act(() => fireEvent.change(screen.getByTestId("review-comment"), { target: { value: "確認しました" } }))
    click(screen.getByTestId("review-approve"))
    expect(post).toHaveBeenCalledWith(
      "/review",
      { keys: ["item:DM.AGE"], comment: "確認しました" },
      expect.objectContaining({ preserveState: false }), // 移った先の props と URL から状態を決め直す
    )
  })

  it("差し戻しは理由が 5 文字になるまで押せず、押すと要素と理由を送る。自分の変更は知らせる", () => {
    show()
    click(screen.getByTestId("ai-row-check:EC.VS.004"))
    expect(within(panel()).getByText("study_build.review.own_notice")).toBeTruthy()
    const reject = screen.getByTestId("review-reject") as HTMLButtonElement
    expect(reject.disabled).toBe(true)
    act(() => fireEvent.change(screen.getByTestId("review-reject-reason"), { target: { value: "不要" } }))
    expect(reject.disabled).toBe(true)
    act(() => fireEvent.change(screen.getByTestId("review-reject-reason"), { target: { value: "プロトコルにない範囲" } }))
    expect(reject.disabled).toBe(false)
    click(reject)
    expect(post).toHaveBeenCalledWith(
      "/review/reject",
      { key: "check:EC.VS.004", reason: "プロトコルにない範囲" },
      expect.objectContaining({ preserveState: false }),
    )
  })

  it("まとめてレビュー済みにするは確かめてから all を送る", () => {
    show()
    click(screen.getByTestId("ai-approve-all"))
    expect(post).not.toHaveBeenCalled()
    click(screen.getByTestId("ai-approve-all-confirm"))
    expect(post).toHaveBeenCalledWith("/review", { all: "1", comment: "" }, expect.objectContaining({ preserveState: false }))
  })

  it("開く要素を受け取ると、その状態の一覧でパネルを開く（前の改訂の差し戻しは記録とリンクだけ）", () => {
    show({ openElement: "check:EC.AE.002" })
    expect(screen.getByTestId("ai-history-check:EC.AE.002")).toBeTruthy()
    expect(panel().getAttribute("data-element")).toBe("check:EC.AE.002")
    expect(within(panel()).getByTestId("review-state").textContent).toBe("差し戻し")
    expect(within(panel()).getByText(/プロトコルにない/)).toBeTruthy()
    expect(within(panel()).getByText("study_build.review.open_rejected").closest("a")?.getAttribute("href")).toBe("/versions/r1#elements")
    expect(screen.queryByTestId("review-approve")).toBeNull()
    expect(screen.queryByTestId("review-reject")).toBeNull()
    // 次の未レビューへ
    click(screen.getByTestId("review-next"))
    expect(panel().getAttribute("data-element")).toBe("item:DM.AGE")
    expect(screen.getByTestId("review-approve")).toBeTruthy()
  })

  it("レビュー済みの要素は決めた人とコメントを出し、操作は出さない", () => {
    show({ openElement: "item:VS.HEIGHT" })
    expect(within(screen.getByTestId("review-decision")).getByText("確認済み")).toBeTruthy()
    expect(screen.queryByTestId("review-approve")).toBeNull()
  })

  it("最新でない改訂では最新の改訂へのリンクだけで、操作は出さない", () => {
    show({ review: review({ latest: false, latest_label: "r3", latest_url: "/versions/r3#elements" }) })
    expect(within(screen.getByTestId("not-latest")).getByText("study_build.review.open_latest").getAttribute("href")).toBe(
      "/versions/r3#elements",
    )
    expect(screen.queryByTestId("ai-approve-all")).toBeNull()
    click(screen.getByTestId("ai-row-item:DM.AGE"))
    expect(screen.queryByTestId("review-approve")).toBeNull()
  })

  it("権限のない人には操作を出さず、そう書く", () => {
    show({ review: review({ can_review: false }) })
    expect(screen.getByTestId("readonly-review")).toBeTruthy()
    expect(screen.queryByTestId("ai-approve-all")).toBeNull()
    click(screen.getByTestId("ai-row-item:DM.AGE"))
    expect(screen.queryByTestId("review-approve")).toBeNull()
  })

  it("AI の要素がなければそう出す", () => {
    show({ list: { rows: [], counts: { unreviewed: 0, approved: 0, rejected: 0 }, human: [] }, review: null })
    expect(screen.getByTestId("ai-changes-count").textContent).toBe("study_build.ai_changes.none")
    expect(screen.queryByTestId("ai-filter")).toBeNull()
  })
})
