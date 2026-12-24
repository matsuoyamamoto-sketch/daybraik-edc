// 日付不明を許す日付（partial_date）の入力欄（DS-05 5.1。2026-12-13 のユーザーの選択: 文字の欄＋カレンダー）を jsdom で描画する:
// 文字の欄はそのまま打てる。カレンダーで日を選ぶと YYYY-MM-DD、「日は不明」で表示中の年月の YYYY-MM-UN、「月日は不明」で YYYY-UN-UN。
// 「月日は不明」は spec の allow_unknown: month_day の項目だけ（省略時は日だけ）。読み取り専用ではカレンダーを出さない
import { MantineProvider } from "@mantine/core"
import { DatesProvider } from "@mantine/dates"
import { act, fireEvent, render, screen } from "@testing-library/react"
import { describe, expect, it, vi } from "vitest"

vi.mock("@inertiajs/react", () => ({
  usePage: () => ({ props: { messages: {}, errors: {} } }),
}))

import { ItemField, type ItemFieldProps } from "@/components/form/ItemField"
import { parsePartial } from "@/components/form/PartialDateInput"
import type { ItemDef } from "@/types/data_capture"

const item = (allow: "day" | "month_day"): ItemDef => ({
  oid: "CMSTDAT",
  label: "開始日",
  data_type: "partial_date",
  allow_unknown: allow,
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
})

function field(allow: "day" | "month_day", value: string, over: Partial<ItemFieldProps> = {}) {
  const onChange = vi.fn()
  render(
    <MantineProvider env="test">
      <DatesProvider settings={{ locale: "ja" }}>
        <ItemField
          item={item(allow)}
          value={value}
          notDone={false}
          draft={undefined}
          stored={undefined}
          reasonRequired={false}
          hiddenWithValue={false}
          readOnly={false}
          testId="f-CMSTDAT"
          onChange={onChange}
          {...over}
        />
      </DatesProvider>
    </MantineProvider>,
  )
  return onChange
}

describe("partial_date の入力欄", () => {
  it("欄の文字から選んだ日と最初に見せる月を読む（全角・/ も。日が不明なら日は選ばない）", () => {
    expect(parsePartial("2027-03-15")).toEqual({ day: "2027-03-15", month: "2027-03-01" })
    expect(parsePartial("２０２７/3/5")).toEqual({ day: "2027-03-05", month: "2027-03-01" })
    expect(parsePartial("2027-03-UN")).toEqual({ day: null, month: "2027-03-01" })
    expect(parsePartial("2027-un-un")).toEqual({ day: null, month: "2027-01-01" })
    expect(parsePartial("2027-02-30")).toEqual({ day: null, month: "2027-02-01" })
    expect(parsePartial("2027-13")).toEqual({ day: null, month: null })
    expect(parsePartial("")).toEqual({ day: null, month: null })
  })

  it("文字の欄はそのまま打てる。省略時（day）の案内は日だけ", () => {
    const onChange = field("day", "")
    const input = screen.getByTestId("f-CMSTDAT") as HTMLInputElement
    expect(input.placeholder).toBe("form.placeholders.partial_date_day")
    act(() => fireEvent.change(input, { target: { value: "2027-03-UN" } }))
    expect(onChange).toHaveBeenLastCalledWith({ value: "2027-03-UN" })
  })

  it("カレンダー: 欄の月から開き、日を選ぶと YYYY-MM-DD。「日は不明」は表示中の年月。省略時は「月日は不明」を出さない", () => {
    const onChange = field("day", "2027-03-UN")
    act(() => fireEvent.click(screen.getByTestId("f-CMSTDAT-calendar")))
    const picker = screen.getByTestId("f-CMSTDAT-picker")
    expect(screen.queryByTestId("f-CMSTDAT-month-unknown")).toBeNull()
    expect(screen.getByTestId("f-CMSTDAT-day-unknown").textContent).toBe("form.partial.day_unknown")
    const day15 = Array.from(picker.querySelectorAll("button")).find((b) => b.textContent === "15" && !b.hasAttribute("data-outside"))!
    act(() => fireEvent.click(day15))
    expect(onChange).toHaveBeenLastCalledWith({ value: "2027-03-15" })
    act(() => fireEvent.click(screen.getByTestId("f-CMSTDAT-calendar")))
    act(() => fireEvent.click(screen.getByTestId("f-CMSTDAT-day-unknown")))
    expect(onChange).toHaveBeenLastCalledWith({ value: "2027-03-UN" })
  })

  it("month_day は「月日は不明」で表示中の年（YYYY-UN-UN）。案内も月日の形", () => {
    const onChange = field("month_day", "2019-UN-UN")
    expect((screen.getByTestId("f-CMSTDAT") as HTMLInputElement).placeholder).toBe("form.placeholders.partial_date")
    act(() => fireEvent.click(screen.getByTestId("f-CMSTDAT-calendar")))
    act(() => fireEvent.click(screen.getByTestId("f-CMSTDAT-month-unknown")))
    expect(onChange).toHaveBeenLastCalledWith({ value: "2019-UN-UN" })
  })

  it("読み取り専用ではカレンダーを出さない", () => {
    field("month_day", "2027-03-15", { readOnly: true })
    expect(screen.queryByTestId("f-CMSTDAT-calendar")).toBeNull()
  })
})
