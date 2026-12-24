// 割付のシミュレーションのタブ（DS-09 11 章。段階 22）を jsdom で描画する: 版の因子ごとの同じ割合の既定値（0.1% 単位で、余りは
// 最後の水準）・合計の表示・送る値（版と想定）・施設ごとの施設の因子（割合なし）・割付表方式の版・一覧（実行中の読み直し・報告は新しいタブ）
import { MantineProvider } from "@mantine/core"
import { act, fireEvent, render, screen } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"
import type { SimulationRow, SimulationsProps, SimVersion } from "@/types/randomization"

const { formPost, reload, pageProps } = vi.hoisted(() => ({
  formPost: vi.fn(),
  reload: vi.fn(),
  pageProps: { messages: {}, errors: {} as Record<string, string> },
}))

vi.mock("@inertiajs/react", async () => {
  const React = await vi.importActual<typeof import("react")>("react")
  return {
    Head: () => null,
    usePage: () => ({ props: pageProps }),
    router: { post: vi.fn(), reload, on: () => () => undefined, visit: vi.fn(), get: vi.fn() },
    useForm: <T extends Record<string, unknown>>(initial: T) => {
      const [data, setState] = React.useState(initial)
      const transform = React.useRef((d: T) => d as unknown)
      return {
        data,
        processing: false,
        errors: {},
        setData: (key: keyof T | ((d: T) => T), value?: unknown) =>
          setState((d) => (typeof key === "function" ? key(d) : { ...d, [key]: value })),
        transform: (fn: (d: T) => unknown) => {
          transform.current = fn
        },
        post: (url: string) => formPost(url, transform.current(data)),
      }
    },
  }
})

import RandomizationSimulations, { equalPercents, percentSum } from "@/pages/Randomization/Simulations"

const wrap = (node: ReactNode) => render(<MantineProvider env="test">{node}</MantineProvider>)

const mz: SimVersion = {
  id: 12, label: "u1", kind: "uat", method: "最小化法", list: false,
  factors: [
    { item: "ECOG.ECOG101", label: "ECOG", site: false, levels: [{ code: "0", label: "0" }, { code: "1", label: "1" }, { code: "2", label: "2" }] },
    { item: "SYS.SITE", label: "施設", site: true, levels: null },
    { item: "DM.SEX", label: "性別", site: false, levels: [{ code: "M", label: "M（男性）" }, { code: "F", label: "F（女性）" }] },
  ],
}
const list: SimVersion = { id: 11, label: "r2", kind: "draft", method: "割付表", list: true, factors: [] }

const row = (extra: Partial<SimulationRow> = {}): SimulationRow => ({
  id: 5, requested_at: "2026-12-21T01:00:00Z", finished_at: null, requested_by: "割付 太郎（rand）", version: "u1",
  subjects: 200, sites: 10, reps: 10000, seed: 42, status: "queued", rule_check: null, report: false, error: null, ...extra,
})

const props = (extra: Partial<SimulationsProps> = {}): SimulationsProps => ({
  unblinded: true,
  study: { id: 3, oid: "EX-001" },
  method: "最小化法",
  tabs: { active: "simulations", items: ["allocations", "simulations"].map((key) => ({ key, label: key, url: `/studies/3/randomization/${key}` })) },
  versions: [mz, list],
  current_version_id: 12,
  simulations: [],
  poll: false,
  defaults: { subjects: 100, sites: 10, reps: 10000, seed: 123 },
  limits: { subjects: { min: 2, max: 2000 }, sites: { min: 1, max: 200 }, reps: { min: 100, max: 20000 }, seed: { min: 1, max: 2147483647 }, work: 10000000 },
  urls: { create: "/studies/3/randomization/simulations" },
  ...extra,
})

describe("割付のシミュレーションのタブ", () => {
  beforeEach(() => {
    formPost.mockReset()
    reload.mockReset()
  })

  it("同じ割合の既定値は 0.1% 単位で、余りは最後の水準。合計は 0.1% 単位で足す", () => {
    expect(equalPercents(mz.factors)).toEqual({ "ECOG.ECOG101": { 0: "33.3", 1: "33.3", 2: "33.4" }, "DM.SEX": { M: "50", F: "50" } })
    expect(percentSum({ a: "33.3", b: "33.3", c: "33.4" })).toBe(100)
    expect(percentSum({ a: "0.1", b: "0.2" })).toBe(0.3)
    expect(percentSum({ a: "33.33", b: "66.67" })).toBeNull()
    expect(percentSum({ a: "", b: "100" })).toBeNull()
  })

  it("版の因子ごとに割合を入れ、合計を見せ、版と想定を送る（施設ごとの施設の因子は割合を持たない）", () => {
    wrap(<RandomizationSimulations {...props()} />)
    expect(screen.getByTestId("sim-percent-ECOG.ECOG101-2")).toHaveProperty("value", "33.4")
    expect(screen.queryByTestId("sim-percent-SYS.SITE-001")).toBeNull()
    expect(screen.getByText("randomization.simulations.factor_site")).toBeTruthy()
    act(() => fireEvent.change(screen.getByTestId("sim-percent-DM.SEX-M"), { target: { value: "62.5" } }))
    expect(screen.getByTestId("sim-sum-DM.SEX").textContent).toBe("randomization.simulations.sum")
    act(() => fireEvent.change(screen.getByTestId("sim-percent-DM.SEX-F"), { target: { value: "37.5" } }))
    act(() => fireEvent.change(screen.getByTestId("sim-subjects"), { target: { value: "60" } }))
    act(() => fireEvent.click(screen.getByTestId("sim-submit")))
    expect(formPost).toHaveBeenCalledWith("/studies/3/randomization/simulations", {
      version_id: "12",
      assumptions: {
        subjects: 60, sites: 10, reps: 10000, seed: 123,
        percents: { "ECOG.ECOG101": { 0: "33.3", 1: "33.3", 2: "33.4" }, "DM.SEX": { M: "62.5", F: "37.5" } },
      },
    })
  })

  it("割付表方式の版は対象外として送らせない", () => {
    wrap(<RandomizationSimulations {...props({ current_version_id: 11 })} />)
    expect(screen.getByTestId("sim-list-method")).toBeTruthy()
    expect(screen.queryByTestId("sim-submit")).toBeNull()
  })

  it("一覧: 実行中なら 5 秒ごとに読み直し、完了の行は報告を新しいタブで開く。失敗は R の NG の行を見せる", () => {
    vi.useFakeTimers()
    try {
      wrap(
        <RandomizationSimulations
          {...props({
            poll: true,
            simulations: [
              row(),
              row({ id: 4, status: "done", rule_check: "match", report: true, report_url: "/studies/3/randomization/simulations/4" }),
              row({ id: 3, status: "failed", error: "NG  [R] 条件の形式が違います" }),
            ],
          })}
        />,
      )
      expect(screen.getByTestId("sim-polling")).toBeTruthy()
      act(() => vi.advanceTimersByTime(5000))
      expect(reload).toHaveBeenCalledWith({ only: ["simulations", "poll"] })
      const link = screen.getByTestId("sim-report-4")
      expect(link.getAttribute("href")).toBe("/studies/3/randomization/simulations/4")
      expect(link.getAttribute("target")).toBe("_blank")
      expect(link.getAttribute("rel")).toContain("noopener")
      expect(screen.queryByTestId("sim-report-5")).toBeNull()
      expect(screen.getByTestId("sim-error-3").textContent).toBe("NG  [R] 条件の形式が違います")
    } finally {
      vi.useRealTimers()
    }
  })
})
