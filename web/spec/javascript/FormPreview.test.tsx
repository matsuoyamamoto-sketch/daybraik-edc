// フォームのプレビュー（components/spec/FormPreview.tsx。DS-03 11 章、2026-12-13 のユーザーの選択）を jsdom で描画する:
// 「プレビュー」で定義を読んで入力画面と同じ部品で描く、入力のたびに評価を頼み（表示条件・入力の誤り）、繰り返しグループの行を足す・消す、
// 「チェックを試す」の判定（クエリになるものは項目の下にも）と、値を変えた後の知らせ。サーバの代わりに fetch と postJson を置き換える
import { MantineProvider } from "@mantine/core"
import { DatesProvider } from "@mantine/dates"
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react"
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"
import type { ItemDef } from "@/types/data_capture"

const { postJson } = vi.hoisted(() => ({ postJson: vi.fn() }))
vi.mock("@/lib/http", () => ({ postJson, SERVER_CONTACT_EVENT: "edc:server-contact" }))
vi.mock("@inertiajs/react", () => ({ usePage: () => ({ props: { messages: {}, errors: {} } }) }))

import FormPreviewButton, { previewPayload, type PreviewLogic } from "@/components/spec/FormPreview"

const item = (over: Partial<ItemDef>): ItemDef => ({
  oid: "X",
  label: "X",
  data_type: "integer",
  required: false,
  control: "auto",
  unit: null,
  help: null,
  length: null,
  significant_digits: null,
  range: null,
  show_if: null,
  derivation: null,
  retired: false,
  choices: null,
  ...over,
})
const form = {
  oid: "AE",
  name: "有害事象",
  instructions: null,
  version: "r2",
  groups: [
    {
      oid: "AE_HEAD",
      label: null,
      repeating: false,
      layout: "vertical",
      items: [item({ oid: "AEYN", label: "有害事象あり", data_type: "text" }), item({ oid: "OLD", label: "使用終了", retired: true })],
    },
    {
      oid: "AE_MAIN",
      label: "有害事象",
      repeating: true,
      layout: "vertical",
      items: [item({ oid: "AETERM", label: "事象名", data_type: "text" }), item({ oid: "AEGR", label: "Grade" })],
    },
  ],
}
const empty: PreviewLogic = { hidden: [], derived: {}, errors: {}, input_errors: {} }

function mockFetch(checks = 2) {
  const fetchMock = vi.fn(() => Promise.resolve({ ok: true, json: () => Promise.resolve({ form, logic: empty, checks }) }))
  vi.stubGlobal("fetch", fetchMock)
  return fetchMock
}

const open = async () => {
  render(
    <MantineProvider>
      <DatesProvider settings={{}}>
        <FormPreviewButton url="/studies/1/versions/r2/preview/AE" name="有害事象" />
      </DatesProvider>
    </MantineProvider>,
  )
  fireEvent.click(screen.getByTestId("preview-open"))
  await screen.findByTestId("preview-group-AE_MAIN")
}
const type = (testId: string, value: string) => fireEvent.change(screen.getByTestId(testId), { target: { value } })

beforeEach(() => postJson.mockReset())
afterEach(() => vi.unstubAllGlobals())

describe("フォームのプレビュー", () => {
  it("開くと定義を読み、入力のたびに評価を頼んで表示条件・入力の誤りを出す（保存はしない）", async () => {
    const fetchMock = mockFetch()
    postJson.mockResolvedValue({ ...empty, input_errors: { "AE_HEAD.1.AEYN": "形が正しくありません。" } })
    await open()
    expect(fetchMock).toHaveBeenCalledWith(
      "/studies/1/versions/r2/preview/AE",
      expect.objectContaining({ headers: { Accept: "application/json" } }),
    )
    expect(screen.getByText("study_build.preview.note")).toBeTruthy()
    expect(screen.queryByTestId("preview-AE_HEAD.1.OLD")).toBeNull() // 使用終了の項目は出さない（新しい入力で使わない）
    type("preview-AE_HEAD.1.AEYN", "abc")
    await waitFor(() => expect(postJson).toHaveBeenCalled())
    expect(postJson.mock.calls[0][0]).toBe("/studies/1/versions/r2/preview/AE")
    expect(postJson.mock.calls[0][1]).toEqual({
      rows: { AE_HEAD: [{ key: "1", values: { AEYN: { value: "abc", not_done: false } } }], AE_MAIN: [] },
      checks: false,
    })
    expect(await screen.findByTestId("preview-AE_HEAD.1.AEYN-error")).toBeTruthy()
  })

  it("繰り返しグループは行を足す・消すができ、非表示のセルは出さない", async () => {
    mockFetch()
    postJson.mockResolvedValue({ ...empty, hidden: ["AE_MAIN.n2.AEGR"] })
    await open()
    act(() => fireEvent.click(screen.getByTestId("preview-add-AE_MAIN")))
    act(() => fireEvent.click(screen.getByTestId("preview-add-AE_MAIN")))
    expect(screen.getByTestId("preview-row-AE_MAIN-n1")).toBeTruthy()
    type("preview-AE_MAIN.n2.AETERM", "発熱")
    await waitFor(() => expect(screen.queryByTestId("preview-AE_MAIN.n2.AEGR")).toBeNull())
    expect(screen.getByTestId("preview-AE_MAIN.n1.AEGR")).toBeTruthy()
    act(() => fireEvent.click(screen.getAllByText("study_build.preview.remove_row")[0]))
    expect(screen.queryByTestId("preview-row-AE_MAIN-n1")).toBeNull()
  })

  it("「チェックを試す」の判定を一覧に出し、クエリになるものは項目の下にも出す。値を変えると今の値の判定でないと知らせる", async () => {
    mockFetch()
    const checks = [
      { oid: "EC.AE.001", cell: "AE_HEAD.1.AEYN", outcome: "fail", message: "有害事象を確認してください。", external: [], error: null },
      {
        oid: "EC.AE.002",
        cell: "AE_HEAD.1.AEYN",
        outcome: "skip",
        message: "同意日以降にしてください。",
        external: ["IC.DSSTDAT"],
        error: null,
      },
    ]
    postJson.mockResolvedValue({ ...empty, checks })
    await open()
    type("preview-AE_HEAD.1.AEYN", "Y")
    act(() => fireEvent.click(screen.getByTestId("preview-run-checks")))
    await screen.findByTestId("preview-check-results")
    expect(postJson).toHaveBeenLastCalledWith("/studies/1/versions/r2/preview/AE", expect.objectContaining({ checks: true }))
    expect(screen.getByTestId("preview-check-EC.AE.001-1").textContent).toContain("study_build.preview.outcomes.fail")
    expect(screen.getByTestId("preview-check-EC.AE.002-1").textContent).toContain("study_build.preview.external")
    expect(screen.getByTestId("preview-AE_HEAD.1.AEYN-check").textContent).toContain("有害事象を確認してください。")
    expect(screen.queryByTestId("preview-checks-stale")).toBeNull()
    type("preview-AE_HEAD.1.AEYN", "N")
    expect(screen.getByTestId("preview-checks-stale")).toBeTruthy()
  })

  it("対象のチェックがなければ「チェックを試す」は押せない。送る形は自動計算の項目を入れない", async () => {
    mockFetch(0)
    await open()
    expect(screen.getByTestId("preview-run-checks")).toHaveProperty("disabled", true)
    expect(screen.getByText("study_build.preview.no_checks")).toBeTruthy()
    const derived = { ...form, groups: [{ ...form.groups[0], items: [item({ oid: "AGE", derivation: "1" }), item({ oid: "N" })] }] }
    const drafts = {
      "AE_HEAD.1.AGE": { value: "9", notDone: false, reason: "" },
      "AE_HEAD.1.N": { value: null, notDone: true, reason: "" },
    }
    expect(previewPayload(derived, { AE_HEAD: ["1"] }, drafts)).toEqual({
      AE_HEAD: [{ key: "1", values: { N: { value: null, not_done: true } } }],
    })
  })
})
