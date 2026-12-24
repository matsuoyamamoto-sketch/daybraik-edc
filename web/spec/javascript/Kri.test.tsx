// KRI の画面（DS-12 10 章。15-7）を jsdom で描画する: すべての指標と試験の中央値の行（中央値のない指標は空）、値の形（率は %、
// 小数は DB と同じ桁、値がなければ —）、列の見出しでの並べ替え（値のない施設はいつも最後）、基準日と猶予日数、CSV は出力の画面への
// 案内だけ（出力を依頼できない人には出さない）
import { MantineProvider } from "@mantine/core"
import { act, fireEvent, render, screen, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { describe, expect, it, vi } from "vitest"
import type { KriMetric, KriProps } from "@/types/kri"

vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
  usePage: () => ({ props: { messages: {}, errors: {} } }),
}))

import KriIndex, { formatKri, sortRows } from "@/pages/Kri/Index"

const wrap = (node: ReactNode) => render(<MantineProvider env="test">{node}</MantineProvider>)
const metric = (key: string, type: KriMetric["type"], scale: number | null = null, median = false): KriMetric => ({
  key, type, scale, label: `L:${key}`, help: `H:${key}`, median,
})
const METRICS = [
  metric("subjects", "integer"),
  metric("missing_form_rate", "rate", 3, true),
  metric("queries_per_100", "decimal", 2, true),
  metric("median_answer_days", "decimal", 1, true),
  metric("deviations", "integer", null, true),
]
const props = (extra: Partial<KriProps> = {}): KriProps => ({
  study: { id: 1, oid: "KRI-T" },
  ref_date: "2026-12-17",
  grace_days: 7,
  metrics: METRICS,
  rows: [
    { site_code: "001", name: "架空病院 A", values: { subjects: 3, missing_form_rate: 0.4, queries_per_100: 12.5, median_answer_days: 2, deviations: 1 } },
    { site_code: "002", name: "架空病院 B", values: { subjects: 12, missing_form_rate: null, queries_per_100: 3.25, median_answer_days: null, deviations: 0 } },
    { site_code: "003", name: "架空病院 C", values: { subjects: 1, missing_form_rate: 0.125, queries_per_100: 0, median_answer_days: 5.5, deviations: 4 } },
  ],
  median: { missing_form_rate: 0.263, queries_per_100: 3.25, median_answer_days: 3.8, deviations: 1 },
  exports_url: "/studies/1/exports",
  ...extra,
})
const sites = () => screen.getAllByTestId(/^kri-row-/).map((r) => r.getAttribute("data-testid")!.replace("kri-row-", ""))

describe("KRI の画面", () => {
  it("すべての指標と試験の中央値の行を出し、値の形をそろえる（率は %、小数は DB の桁、値がなければ —）", () => {
    wrap(<KriIndex {...props()} />)
    expect(screen.getByTestId("kri-basis").textContent).toBe("kri.basis")
    const row = within(screen.getByTestId("kri-row-001")).getAllByRole("cell").map((c) => c.textContent)
    expect(row).toEqual(["001架空病院 A", "3", "40.0%", "12.50", "2.0", "1"])
    const empty = within(screen.getByTestId("kri-row-002")).getAllByRole("cell").map((c) => c.textContent)
    expect(empty).toEqual(["002架空病院 B", "12", "—", "3.25", "—", "0"])
    // 中央値は中央値を出す指標だけ（症例数は空）
    const median = within(screen.getByTestId("kri-median")).getAllByRole("columnheader").map((c) => c.textContent)
    expect(median).toEqual(["kri.median", "", "26.3%", "3.25", "3.8", "1"])
    expect(within(screen.getByTestId("kri-definitions")).getByText("H:missing_form_rate")).toBeTruthy()
    expect(screen.getByTestId("kri-csv").querySelector("a")?.getAttribute("href")).toBe("/studies/1/exports")
  })

  it("列の見出しを押すと並べ替える（数の列は多い順から。値のない施設はいつも最後）", () => {
    wrap(<KriIndex {...props()} />)
    expect(sites()).toEqual(["001", "002", "003"])
    act(() => fireEvent.click(screen.getByTestId("kri-sort-missing_form_rate")))
    expect(sites()).toEqual(["001", "003", "002"])
    expect(screen.getByTestId("kri-sort-missing_form_rate").closest("th")?.getAttribute("aria-sort")).toBe("descending")
    act(() => fireEvent.click(screen.getByTestId("kri-sort-missing_form_rate")))
    expect(sites()).toEqual(["003", "001", "002"])
    act(() => fireEvent.click(screen.getByTestId("kri-sort-subjects")))
    expect(sites()).toEqual(["002", "001", "003"])
    act(() => fireEvent.click(screen.getByTestId("kri-sort-site_code")))
    expect(sites()).toEqual(["001", "002", "003"])
    act(() => fireEvent.click(screen.getByTestId("kri-sort-site_code")))
    expect(sites()).toEqual(["003", "002", "001"])
  })

  it("指標の列は見出し・値・中央値を中央に揃え、施設の列は左のまま（2026-12-17 の依頼）", () => {
    wrap(<KriIndex {...props()} />)
    const align = (el: Element | null) => (el as HTMLElement).style.textAlign
    const th = screen.getByTestId("kri-sort-missing_form_rate").closest("th")
    expect(align(th)).toBe("center")
    expect(align(within(th as HTMLElement).getByText("L:missing_form_rate"))).toBe("center") // 折り返した見出しの行も中央
    expect(align(screen.getByTestId("kri-sort-site_code").closest("th"))).toBe("")
    const cells = within(screen.getByTestId("kri-row-001")).getAllByRole("cell")
    expect(cells.map(align)).toEqual(["", "center", "center", "center", "center", "center"])
    const median = within(screen.getByTestId("kri-median")).getAllByRole("columnheader")
    expect(median.slice(1).map(align)).toEqual(["center", "center", "center", "center", "center"])
  })

  it("施設の列と見出しの行を止め、行にマウスを重ねると色を付け、中央値の行を分ける。指標の見出しにマウスを重ねると定義を出す（段階 24-3）", async () => {
    wrap(<KriIndex {...props()} />)
    const table = screen.getByTestId("kri-table")
    expect(table.classList.contains("edc-sticky-first")).toBe(true)
    expect(table.querySelector("thead")?.hasAttribute("data-sticky")).toBe(true)
    expect(screen.getByTestId("kri-row-001").hasAttribute("data-hover")).toBe(true)
    expect(screen.getByTestId("kri-median").classList.contains("edc-kri-median")).toBe(true)
    // 中央値の行は表の下に止める（段階 24-4。施設が多くても比べられる）
    expect(screen.getByTestId("kri-median").closest("tfoot")?.classList.contains("edc-sticky-foot")).toBe(true)
    const button = screen.getByTestId("kri-sort-queries_per_100")
    fireEvent.pointerEnter(button)
    fireEvent.mouseEnter(button)
    expect((await screen.findByRole("tooltip")).textContent).toBe("H:queries_per_100")
    // 施設の列の見出しには吹き出しを付けない
    expect(screen.getByTestId("kri-sort-site_code").closest("[data-expanded]")).toBeNull()
  })

  it("出力を依頼できない人には CSV の案内を出さない。施設がなければその旨を出す", () => {
    wrap(<KriIndex {...props({ exports_url: null, rows: [] })} />)
    expect(screen.queryByTestId("kri-csv")).toBeNull()
    expect(screen.queryByTestId("kri-table")).toBeNull()
    expect(screen.getByText("kri.empty")).toBeTruthy()
  })

  it("形と並べ替えの関数", () => {
    expect(formatKri(METRICS[0], 1234)).toBe("1,234")
    expect(formatKri(METRICS[4], 1.5)).toBe("1.5") // 数の中央値は半端になることがある
    expect(formatKri(METRICS[1], undefined)).toBe("—")
    const rows = props().rows
    expect(sortRows(rows, { key: "median_answer_days", dir: "asc" }).map((r) => r.site_code)).toEqual(["001", "003", "002"])
    expect(sortRows(rows, { key: "deviations", dir: "desc" }).map((r) => r.site_code)).toEqual(["003", "001", "002"])
  })
})
