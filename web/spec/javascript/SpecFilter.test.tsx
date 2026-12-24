// ビューアーの「コードリスト」「チェック」のしぼり込み（DS-03 11 章。2026-12-13 のユーザーの選択: 文字で探す＋条件）を jsdom で描画する。
// 文字は空白で区切った語をすべて含むもの（全角・半角、大文字・小文字を区別しない）。コードリストは使うフォームと使用終了の選択肢を隠す、
// チェックはフォーム（対象と式が参照するフォーム）・種類・状態で選べる
import { MantineProvider } from "@mantine/core"
import { act, fireEvent, render, screen, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { describe, expect, it, vi } from "vitest"

vi.mock("@inertiajs/react", () => ({
  usePage: () => ({ props: { messages: {}, errors: {} } }),
  router: { post: vi.fn(), visit: vi.fn(), on: () => () => undefined },
}))

import SpecChecks from "@/components/spec/SpecChecks"
import SpecCodelists from "@/components/spec/SpecCodelists"
import { matchText } from "@/components/spec/SpecFilterBar"
import type { SpecCheck, SpecCodelist } from "@/types/spec_view"

const forms = [
  { oid: "DM", name: "患者背景" },
  { oid: "AE", name: "有害事象" },
  { oid: "VS", name: "バイタル" },
]

const codelists: SpecCodelist[] = [
  {
    oid: "CL.SEX",
    name: "性別",
    data_type: "text",
    ct: "C66731",
    used_by: ["DM.SEX"],
    auto: false,
    items: [
      { code: "M", decode: "男性", retired: null },
      { code: "F", decode: "女性", retired: null },
      { code: "U", decode: "不明", retired: "プロトコル 2.0 で廃止" },
    ],
  },
  {
    oid: "CL.NY",
    name: "はい/いいえ",
    data_type: "text",
    ct: "",
    used_by: ["AE.AESER", "AE.AEONGO"],
    auto: false,
    items: [
      { code: "Y", decode: "はい", retired: null },
      { code: "N", decode: "いいえ", retired: null },
    ],
  },
]

const check = (over: Partial<SpecCheck>): SpecCheck => ({
  oid: "EC.X",
  name: "チェック",
  category: "範囲",
  target: { raw: "DM.AGE", text: "年齢" },
  condition: null,
  assert: null,
  message: null,
  run_on: "入力時",
  active: true,
  deviation: false,
  forms: ["DM"],
  tests: 1,
  origin: null,
  source: null,
  ...over,
})

const checks: SpecCheck[] = [
  check({ oid: "EC.DM.001", name: "年齢の確認", assert: { raw: "DM.AGE >= 18", text: "「年齢」 ≥ 18" }, message: "18 歳未満です" }),
  check({
    oid: "EC.AE.001",
    name: "転帰日は発現日以降",
    category: "整合性",
    target: { raw: "AE.AEENDAT", text: "転帰日" },
    forms: ["AE"],
    origin: "ai",
  }),
  check({
    oid: "EC.VS.001",
    name: "同意取得日より後",
    category: "フォーム間",
    target: { raw: "VS.VSDAT", text: "測定日" },
    forms: ["VS", "DM"],
    active: false,
    deviation: true,
  }),
]

const wrap = (node: ReactNode) => render(<MantineProvider env="test">{node}</MantineProvider>)
const type = (testId: string, value: string) => act(() => fireEvent.change(screen.getByTestId(testId), { target: { value } }))
const choose = (testId: string, label: string) => {
  act(() => fireEvent.click(screen.getByTestId(testId)))
  act(() => fireEvent.click(screen.getByRole("option", { name: label })))
}
const shownOids = (prefix: string) =>
  Array.from(document.querySelectorAll(`[data-testid^="${prefix}"]`)).map((e) => e.getAttribute("data-testid")!.slice(prefix.length))

describe("ビューアーのしぼり込み", () => {
  it("文字: 空白で区切った語をすべて含む（全角・半角、大文字・小文字を区別しない）", () => {
    expect(matchText(["EC.DM.001", "年齢の確認"], "ｅｃ．ｄｍ 年齢")).toBe(true)
    expect(matchText(["EC.DM.001", "年齢の確認"], "ec 体重")).toBe(false)
    expect(matchText([null, undefined, ""], "")).toBe(true)
  })

  it("コードリスト: 文字（コード・表示・使う項目も）と使うフォームでしぼり、使用終了の選択肢を隠せる。件数と、合うものがないときの文", () => {
    wrap(<SpecCodelists codelists={codelists} forms={forms} />)
    expect(shownOids("spec-codelist-CL.")).toEqual(["SEX", "NY"])
    expect(screen.queryByTestId("spec-codelists-filter-count")).toBeNull() // しぼっていなければ件数は出さない
    type("spec-codelists-filter-search", "いいえ")
    expect(shownOids("spec-codelist-CL.")).toEqual(["NY"])
    expect(screen.getByTestId("spec-codelists-filter-count").textContent).toBe("study_build.viewer.filter.count")
    type("spec-codelists-filter-search", "ae.aeser")
    expect(shownOids("spec-codelist-CL.")).toEqual(["NY"])
    type("spec-codelists-filter-search", "")
    choose("spec-codelists-filter-form", "DM 患者背景")
    expect(shownOids("spec-codelist-CL.")).toEqual(["SEX"])
    expect(within(screen.getByTestId("spec-codelist-CL.SEX")).getByText("不明")).toBeTruthy()
    act(() => fireEvent.click(screen.getByTestId("spec-codelists-filter-retired")))
    expect(within(screen.getByTestId("spec-codelist-CL.SEX")).queryByText("不明")).toBeNull()
    expect(within(screen.getByTestId("spec-codelist-CL.SEX")).getByText("男性")).toBeTruthy()
    type("spec-codelists-filter-search", "はい")
    expect(screen.getByTestId("spec-codelists-filter-none")).toBeTruthy()
  })

  it("コードリスト: フォームの選択肢は、コードリストを使うフォームだけ", () => {
    wrap(<SpecCodelists codelists={codelists} forms={forms} />)
    act(() => fireEvent.click(screen.getByTestId("spec-codelists-filter-form")))
    expect(screen.getAllByRole("option").map((o) => o.textContent)).toEqual(["DM 患者背景", "AE 有害事象"])
  })

  it("チェック: 文字（式の元の形と読める形・クエリ文も）、フォーム（式が参照するフォームも）、種類、状態でしぼる", () => {
    wrap(<SpecChecks checks={checks} forms={forms} />)
    expect(shownOids("spec-check-EC.")).toEqual(["DM.001", "AE.001", "VS.001"])
    type("spec-checks-filter-search", "≥ 18")
    expect(shownOids("spec-check-EC.")).toEqual(["DM.001"])
    type("spec-checks-filter-search", "18 歳未満")
    expect(shownOids("spec-check-EC.")).toEqual(["DM.001"])
    type("spec-checks-filter-search", "")
    choose("spec-checks-filter-form", "DM 患者背景")
    expect(shownOids("spec-check-EC.")).toEqual(["DM.001", "VS.001"]) // VS のチェックも DM を参照する
    choose("spec-checks-filter-state", "study_build.viewer.filter.states.deviation")
    expect(shownOids("spec-check-EC.")).toEqual(["VS.001"])
    act(() => fireEvent.click(screen.getByTestId("spec-checks-filter-form").parentElement!.querySelector("button")!)) // フォームを外す
    choose("spec-checks-filter-state", "study_build.viewer.filter.states.ai")
    expect(shownOids("spec-check-EC.")).toEqual(["AE.001"])
    choose("spec-checks-filter-category", "範囲")
    expect(screen.getByTestId("spec-checks-filter-none")).toBeTruthy()
    expect(screen.queryByTestId("spec-checks")).toBeNull()
  })

  it("チェック: 状態の有効・無効", () => {
    wrap(<SpecChecks checks={checks} forms={forms} />)
    choose("spec-checks-filter-state", "study_build.viewer.filter.states.inactive")
    expect(shownOids("spec-check-EC.")).toEqual(["VS.001"])
    choose("spec-checks-filter-state", "study_build.viewer.filter.states.active")
    expect(shownOids("spec-check-EC.")).toEqual(["DM.001", "AE.001"])
  })
})
