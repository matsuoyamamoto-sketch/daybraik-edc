// CRF 見本・aCRF（CDASH）の画面（DS-03 決定 11。2026-12-13 のユーザーの決定で、入力画面と同じ部品で描く）を jsdom で描画する:
// 表紙・Visit × フォーム表・フォーム（ItemField・LogRows）、表示条件・計算・選択欄の選択肢の注記、aCRF の CDASH の変数の箱と
// 選択肢のコード、描き終わりの印（サーバの PDF が待つ）
import { MantineProvider } from "@mantine/core"
import { render, screen, within } from "@testing-library/react"
import { afterEach, describe, expect, it, vi } from "vitest"

const messages = {
  form: { not_done: "未実施", derived: "自動計算", retired_item: "使用終了の項目", choose: "選んでください", placeholders: { date: "日付" } },
  study_build: {
    crf_sample: {
      show_if: "表示条件: %{text} のとき",
      derivation: "計算: %{text}",
      choices: "選択肢: %{list}",
      visits: "使う Visit: %{list}",
      no_visits: "使う Visit: なし",
      visits_sep: "・",
      row: "1 行目",
      repeating: "ログ形式です。",
      add_row: "行を足す",
      retired_mark: "（使用終了）",
      soa: "Visit × フォーム表",
      form: "フォーム",
    },
  },
}

vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: { messages, errors: {} } }),
}))

import CrfSample, { cssString, type CrfSampleProps } from "@/pages/StudyVersions/CrfSample"
import type { ItemDef } from "@/types/data_capture"

const item = (over: Partial<ItemDef> & { oid: string }): ItemDef => ({
  label: over.oid,
  data_type: "text",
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

const props = (kind: "blank" | "cdash"): CrfSampleProps => ({
  kind,
  title: kind === "cdash" ? "注釈付き CRF（CDASH）" : "CRF 見本",
  study_name: "架空の試験",
  cover: [
    { label: "プロトコル", value: "EX-001 v1.0" },
    { label: "EDC の版", value: "r3" },
  ],
  footer: { left: 'EX | "P"', right: "CRF 見本", logo: "data:image/svg+xml;base64,PHN2Zy8+" },
  soa: {
    visits: [
      { oid: "SCR", name: "スクリーニング", retired: false },
      { oid: "W4", name: "4 週", retired: false },
    ],
    rows: [{ oid: "DM", name: "患者背景", retired: false, cells: ["on", kind === "cdash" ? "retired" : null] }],
  },
  forms: [
    {
      definition: {
        oid: "DM",
        name: "患者背景",
        instructions: "同意の後に入力する",
        version: "r3",
        groups: [
          {
            oid: "DM_MAIN",
            label: null,
            repeating: false,
            layout: "vertical",
            items: [
              item({ oid: "BRTHDAT", label: "生年月日", data_type: "partial_date", required: true }),
              item({ oid: "AGE", label: "年齢", data_type: "integer", derivation: "age(DM.BRTHDAT, IC.DSSTDAT)" }),
              item({
                oid: "SEX",
                label: "性別",
                data_type: "single_choice",
                control: "radio",
                choices: [
                  { code: "M", label: "男性", retired: false },
                  { code: "F", label: "女性", retired: kind === "cdash" },
                ],
              }),
              item({
                oid: "RACE",
                label: "人種",
                data_type: "single_choice",
                control: "dropdown",
                show_if: "DM.SEX == 'F'",
                choices: [
                  { code: "A", label: "アジア", retired: false },
                  { code: "W", label: "白人", retired: false },
                ],
              }),
            ],
          },
          {
            oid: "DM_LOG",
            label: "既往歴",
            repeating: true,
            layout: "table",
            items: [item({ oid: "MHTERM", label: "疾患名" })],
          },
        ],
      },
      visits: [
        { name: "スクリーニング", retired: false },
        { name: "4 週", retired: kind === "cdash" },
      ],
      datasets: kind === "cdash" ? { DM_MAIN: "DM", DM_LOG: "DMR1" } : {},
      retired: null,
      notes: {
        BRTHDAT: kind === "cdash" ? { cdash: "BRTHDAT" } : {},
        AGE: { derivation: "「生年月日」 からの満年齢", ...(kind === "cdash" ? { cdash: "AGE" } : {}) },
        SEX: kind === "cdash" ? { cdash: "SEX" } : {},
        RACE: { show_if: "「性別」 = 女性", ...(kind === "cdash" ? { cdash: "DMRACE" } : {}) },
        MHTERM: kind === "cdash" ? { cdash: "MHTERM" } : {},
      },
    },
  ],
})

function show(kind: "blank" | "cdash") {
  return render(
    <MantineProvider>
      <CrfSample {...props(kind)} />
    </MantineProvider>,
  )
}

afterEach(() => document.documentElement.removeAttribute("data-crf-ready"))

describe("CRF 見本・aCRF の画面", () => {
  it("見本: 表紙・Visit × フォーム表と、入力画面と同じ部品のフォーム。表示条件・計算・選択欄の選択肢を添え、描き終わりの印を付ける", () => {
    show("blank")
    expect(document.documentElement.getAttribute("data-crf-ready")).toBe("1")
    // ページの下の欄: 左にロゴと試験・プロトコル（文字は逃がす）、中央にページ番号、右に文書名
    const css = [...document.querySelectorAll("style")].map((e) => e.textContent ?? "").find((c) => c.includes("@page")) ?? ""
    expect(css).toContain('@bottom-left { content: url("data:image/svg+xml;base64,PHN2Zy8+") "\\2003" "EX | \\"P\\""')
    expect(css).toContain('@bottom-right { content: "CRF 見本"')
    expect(within(screen.getByTestId("crf-cover")).getByText("CRF 見本")).toBeTruthy()
    expect(within(screen.getByTestId("crf-cover-table")).getByText("r3")).toBeTruthy()
    expect(within(screen.getByTestId("crf-soa-DM")).getAllByRole("cell").map((c) => c.textContent)).toEqual(["患者背景 (DM)", "●", ""])

    const form = screen.getByTestId("crf-form-DM")
    expect(form.textContent).toContain("使う Visit: スクリーニング・4 週")
    expect(form.textContent).toContain("同意の後に入力する")
    // 入力画面の部品: 必須の印・未実施のチェック・自動計算の印・ラジオ
    expect(within(screen.getByTestId("crf-item-DM.BRTHDAT")).getByText("未実施")).toBeTruthy()
    const age = screen.getByTestId("crf-item-DM.AGE")
    expect(within(age).getByText("自動計算")).toBeTruthy()
    expect(age.textContent).toContain("計算: 「生年月日」 からの満年齢")
    expect(within(screen.getByTestId("crf-item-DM.SEX")).getAllByRole("radio")).toHaveLength(2)
    const race = screen.getByTestId("crf-item-DM.RACE")
    expect(race.textContent).toContain("表示条件: 「性別」 = 女性 のとき")
    expect(race.textContent).toContain("選択肢: アジア / 白人") // 選択欄は閉じているので選択肢を添える
    expect(screen.getByTestId("crf-item-DM.SEX").textContent).not.toContain("選択肢:") // ラジオは並んでいるので添えない
    // ログ形式は 1 行目を開いた形
    const log = screen.getByTestId("crf-group-DM.DM_LOG")
    expect(log.textContent).toContain("ログ形式です。")
    expect(within(log).getByText("1 行目")).toBeTruthy()
    expect(within(log).getByTestId("crf-item-DM.MHTERM")).toBeTruthy()
    expect(screen.queryAllByTestId(/^crf-ann-/)).toHaveLength(0) // 見本は CDASH の変数を出さない
    expect(screen.queryAllByTestId(/^crf-dataset-/)).toHaveLength(0) // データセットも出さない
    expect(form.querySelector(".crf-ann")).toBeNull()
  })

  it("aCRF: 項目の右に CDASH の変数、右上とグループにデータセット（同じ水色の注釈）、選択肢の後ろにコード。使用終了の選択肢・Visit も残す", () => {
    show("cdash")
    // 右上はフォーム OID のデータセット（灰色の OID の代わり）、繰り返すグループのデータセットはグループの見出しの右
    expect(screen.getByTestId("crf-dataset-DM").textContent).toBe("DM")
    expect(screen.getByTestId("crf-dataset-DM").className).toBe("crf-ann")
    expect(screen.getByTestId("crf-dataset-DM.DM_LOG").textContent).toBe("DMR1")
    expect(screen.queryByTestId("crf-dataset-DM.DM_MAIN")).toBeNull() // フォーム OID と同じものは右上だけ
    expect(screen.getByTestId("crf-ann-DM.BRTHDAT").querySelector(".crf-ann")).toBeTruthy()
    expect(screen.getByTestId("crf-ann-DM.BRTHDAT").textContent).toBe("BRTHDAT")
    expect(screen.getByTestId("crf-ann-DM.AGE").textContent).toBe("AGE")
    const sex = screen.getByTestId("crf-item-DM.SEX")
    expect(within(sex).getByText("男性 (M)")).toBeTruthy()
    expect(within(sex).getByText("女性 (F)（使用終了）")).toBeTruthy()
    expect(screen.getByTestId("crf-item-DM.RACE").textContent).toContain("選択肢: アジア (A) / 白人 (W)")
    expect(screen.getByTestId("crf-form-DM").textContent).toContain("使う Visit: スクリーニング・4 週（使用終了）")
    expect(within(screen.getByTestId("crf-soa-DM")).getAllByRole("cell")[2].textContent).toBe("(●)")
  })

  it("ページの下の欄の文字は逃がす", () => {
    expect(cssString('a"b\\c\nd')).toBe('"a\\"b\\\\c d"')
  })
})
