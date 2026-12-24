// 試験の作成の画面（DS-03 18 章）を jsdom で描画する: 本番環境のほか（uat_sites あり）では UAT 用の施設も作ることを示し、
// 本番環境（uat_sites なし）では示さない（DS-04 3.1。2026-12-16）。本番環境では試験の枠だけを作り、UAT の試験と同じ OID・区分・盲検化に
// することを示す（production。段階 18。2026-12-19）。Inertia（useForm）は代わりのもの
import { MantineProvider } from "@mantine/core"
import { render, screen } from "@testing-library/react"
import type { ReactNode } from "react"
import { describe, expect, it, vi } from "vitest"

vi.mock("@inertiajs/react", async () => {
  const React = await vi.importActual<typeof import("react")>("react")
  return {
    Head: () => null,
    usePage: () => ({ props: { messages: {}, errors: {} } }),
    useForm: <T extends Record<string, unknown>>(initial: T) => {
      const [data, setState] = React.useState(initial)
      return {
        data,
        processing: false,
        errors: {},
        setData: (key: keyof T, value?: unknown) => setState((d) => ({ ...d, [key]: value })),
        post: vi.fn(),
      }
    },
  }
})

import StudiesNew from "@/pages/Studies/New"

const wrap = (node: ReactNode) => render(<MantineProvider env="test">{node}</MantineProvider>)
const props = (uat_sites: string | null, production: string | null = null) => ({
  defaults: { regulatory_category: "gcp", blinding: "double", retention_years: 15 },
  categories: [{ value: "gcp", label: "GCP" }],
  blindings: [{ value: "double", label: "二重盲検" }],
  uat_sites,
  production,
  urls: { create: "/studies" },
})

describe("試験の作成の画面", () => {
  it("本番環境のほかでは UAT 用の施設も作ることを示す", () => {
    wrap(<StudiesNew {...props("この環境では、UAT 用の施設 T01〜T03（テスト施設。準備中）も作ります。")} />)
    expect(screen.getByTestId("uat-sites").textContent).toBe("この環境では、UAT 用の施設 T01〜T03（テスト施設。準備中）も作ります。")
    expect(screen.queryByTestId("production-note")).toBeNull()
  })

  it("本番環境（uat_sites なし）では示さない", () => {
    wrap(<StudiesNew {...props(null)} />)
    expect(screen.queryByTestId("uat-sites")).toBeNull()
  })

  it("本番環境では、試験の枠を作ることと UAT の試験と同じ OID・区分・盲検化にすることを示す", () => {
    const note = "本番環境の試験の枠を作ります。試験 OID・規制の区分・盲検化は UAT の試験と同じにしてください。"
    wrap(<StudiesNew {...props(null, note)} />)
    expect(screen.getByTestId("production-note").textContent).toBe(note)
  })
})
