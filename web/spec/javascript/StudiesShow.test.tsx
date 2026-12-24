// 試験の画面（DS-03 11 章）を jsdom で描画する（段階 24-4）: 題の試験 ID は枠の印で試験名と分け（見出しの読み上げは「ID 試験名」）、
// 状態はホームと同じ色のバッジ、各画面への入口はサイドバーと同じアイコンの付いた押せる行。Inertia は代わりのもの
import { MantineProvider } from "@mantine/core"
import { ModalsProvider } from "@mantine/modals"
import { render, screen, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { describe, expect, it, vi } from "vitest"
import { lockMenu } from "./reviewFixtures"

vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: { messages: {}, errors: {} } }),
  router: { post: vi.fn(), on: () => () => undefined },
  useForm: (data: object) => ({ data, setData: vi.fn(), post: vi.fn(), processing: false }),
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}))

import StudiesShow from "@/pages/Studies/Show"

const wrap = (node: ReactNode) =>
  render(
    <MantineProvider env="test">
      <ModalsProvider>{node}</ModalsProvider>
    </MantineProvider>,
  )

const props = {
  study: {
    id: 1,
    oid: "EX-001",
    name: "架空試験",
    status: "実施中",
    status_code: "active" as const,
    regulatory_category: "GCP",
    blinding: "二重盲検",
    retention_years: 15,
  },
  latest_draft: null,
  latest_published: { label: "v1", url: "/studies/1/versions/1" },
  links: [
    { key: "subjects", label: "症例", url: "/studies/1/subjects" },
    { key: "import", label: "取り込み", url: "/studies/1/spec_imports/new" },
    { key: "sites", label: "施設", url: "/studies/1/sites" },
  ],
  locks: lockMenu(),
  read_warning: null,
  roles: [],
  permission_groups: [],
}

describe("試験の画面（段階 24-4）", () => {
  it("題の試験 ID は枠の印で試験名と分け、見出しの読み上げは「ID 試験名」のまま", () => {
    wrap(<StudiesShow {...props} />)
    const heading = screen.getByRole("heading", { level: 2 })
    expect(heading.textContent).toBe("EX-001 架空試験")
    const oid = within(heading).getByTestId("study-oid")
    expect(oid.tagName).toBe("SPAN") // 見出しの中に置ける要素
    expect(oid.className).toContain("mantine-Badge-root")
  })

  it("状態はホームと同じ色のバッジ、入口はアイコンの付いた押せる行（並び・行き先はサーバのまま）", () => {
    wrap(<StudiesShow {...props} />)
    const status = screen.getByTestId("study-status")
    expect(status.textContent).toBe("実施中")
    expect(status.className).toContain("mantine-Badge-root")
    expect(status.getAttribute("style") ?? "").toContain("blue") // STUDY_STATUS_COLORS の active
    const links = within(screen.getByTestId("study-links")).getAllByRole("link")
    expect(links.map((a) => [a.textContent, a.getAttribute("href")])).toEqual([
      ["症例", "/studies/1/subjects"],
      ["取り込み", "/studies/1/spec_imports/new"],
      ["施設", "/studies/1/sites"],
    ])
    for (const a of links) expect(a.querySelectorAll("svg").length).toBe(2) // 左のアイコンと右の矢印
    expect(links[1].querySelector("svg")?.getAttribute("class")).toContain("icon-file-import") // import はサイドバーにない入口のアイコン
  })

  it("MCP の読み取りの警告の目安は、警告を受け取る人だけに出す。終了した試験では変えられない（OI-B25）", () => {
    const warning = { limit: 500, lock_version: 0, editable: true, url: "/studies/1/read_warning" }
    const { unmount } = wrap(<StudiesShow {...props} />)
    expect(screen.queryByTestId("read-warning")).toBeNull()
    unmount()
    const open = wrap(<StudiesShow {...props} read_warning={warning} />)
    const card = within(screen.getByTestId("read-warning"))
    expect((card.getAllByRole("textbox")[0] as HTMLInputElement).value).toBe("500")
    expect(card.getByRole("button", { name: "studies.read_warning.submit" })).toBeTruthy()
    open.unmount()
    wrap(<StudiesShow {...props} read_warning={{ ...warning, editable: false }} />)
    expect(within(screen.getByTestId("read-warning")).queryByRole("button", { name: "studies.read_warning.submit" })).toBeNull()
  })
})
