// 割付（非盲検）の「出力」タブ（DS-12 7.5・決定 9。15-8）を jsdom で描画する: 形式（CSV は外せない・SAS を足せる）と文字コードを送り、
// 自分の割付群の出力の一覧を出す。ラベルの言語・施設の欄はない（条件は文字コードだけ。2026-12-17 のユーザーの決定）
import { MantineProvider } from "@mantine/core"
import { act, fireEvent, render, screen, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"
import type { ExportJob } from "@/types/exports"
import type { RandExportsProps } from "@/types/randomization"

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
      return {
        data,
        processing: false,
        errors: {},
        setData: (key: keyof T, value: unknown) => setState((d) => ({ ...d, [key]: value })),
        post: (url: string) => formPost(url, data),
      }
    },
  }
})

import RandomizationExports from "@/pages/Randomization/Exports"
import { TEXT_JA } from "./textMessages"

Object.assign(pageProps.messages, TEXT_JA) // 区切りと括弧（言葉のほかのキーはキーのまま出る）

const wrap = (node: ReactNode) => render(<MantineProvider env="test">{node}</MantineProvider>)

const job = (extra: Partial<ExportJob> = {}): ExportJob => ({
  password_url: "/studies/3/randomization/exports/7/password",
  id: 7, number: "exp_01JABCDEFGHJKMNPQRSTVWXYZ0", kind: "rand_assignments", kind_label: "割付群", formats: ["CSV", "SAS"],
  conditions: "UTF-8（BOM 付き）", identifiable: false, status: "done", status_label: "完了",
  requested_at: "2026-12-17 10:00（JST）", snapshot_at: "2026-12-17 10:00:03（JST）", expires_at: "2026-12-24 10:00（JST）", elapsed: null,
  files: [{ name: "EX-001_rand_assignments_20261217T010003Z.zip", rows: 2, bytes: 4096,
            url: "/studies/3/randomization/exports/7/files/EX-001_rand_assignments_20261217T010003Z.zip" }],
  warnings: 0, error: null, ...extra,
})

const props = (extra: Partial<RandExportsProps> = {}): RandExportsProps => ({
  unblinded: true,
  study: { id: 3, oid: "EX-001" },
  method: "最小化法",
  tabs: {
    active: "exports",
    items: ["allocations", "lists", "verifications", "exports"].map((key) => ({ key, label: key, url: `/studies/3/randomization/${key}` })),
  },
  formats: [{ value: "csv", label: "CSV" }, { value: "sas", label: "SAS" }],
  encodings: [{ value: "utf8", label: "UTF-8（BOM 付き）" }, { value: "cp932", label: "Shift_JIS（cp932）" }],
  jobs: [],
  poll: false,
  urls: { create: "/studies/3/randomization/exports" },
  ...extra,
})

describe("割付（非盲検）の出力のタブ", () => {
  beforeEach(() => {
    formPost.mockReset()
    reload.mockReset()
  })

  it("CSV は外せず、SAS と文字コードを選んで送る（言語・施設の欄はない）", () => {
    wrap(<RandomizationExports {...props()} />)
    expect(screen.getByTestId("rand-tab-exports")).toBeTruthy()
    const csv = within(screen.getByTestId("rand-export-format-csv")).queryByRole("checkbox") ?? screen.getByTestId("rand-export-format-csv")
    expect((csv as HTMLInputElement).disabled).toBe(true)
    expect((csv as HTMLInputElement).checked).toBe(true)
    expect(screen.queryByTestId("export-lang")).toBeNull()
    expect(screen.queryByTestId("export-kind")).toBeNull()
    act(() => fireEvent.click(screen.getByTestId("rand-export-format-sas")))
    act(() => fireEvent.click(screen.getByText("Shift_JIS（cp932）")))
    act(() => fireEvent.click(screen.getByTestId("rand-export-submit")))
    expect(formPost).toHaveBeenCalledWith("/studies/3/randomization/exports", { formats: ["csv", "sas"], encoding: "cp932" })
  })

  it("SAS を外しても CSV は残る", () => {
    wrap(<RandomizationExports {...props()} />)
    act(() => fireEvent.click(screen.getByTestId("rand-export-format-sas")))
    act(() => fireEvent.click(screen.getByTestId("rand-export-format-sas")))
    act(() => fireEvent.click(screen.getByTestId("rand-export-submit")))
    expect(formPost).toHaveBeenCalledWith("/studies/3/randomization/exports", { formats: ["csv"], encoding: "utf8" })
  })

  it("自分の割付群の出力の一覧に、非盲検の画面のダウンロードのリンクを出す", () => {
    wrap(<RandomizationExports {...props({ jobs: [job()] })} />)
    const row = screen.getByTestId("export-job-exp_01JABCDEFGHJKMNPQRSTVWXYZ0")
    expect(within(row).getByText("割付群（CSV・SAS）")).toBeTruthy()
    expect(within(row).getByTestId("export-file").getAttribute("href")).toBe(
      "/studies/3/randomization/exports/7/files/EX-001_rand_assignments_20261217T010003Z.zip",
    )
    expect(screen.getByTestId("rand-export-note")).toBeTruthy()
  })
})
