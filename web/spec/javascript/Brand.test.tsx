// ロゴ（DaybrAIk。暫定、2026-12-12 のユーザーの決定）を jsdom で描画する: ログイン前の画面の帯のマークとカードの上の文字入りのロゴ
// （代わりの文はアプリ名）。Inertia（usePage）はテストの代わりのものに置き換える
import { MantineProvider } from "@mantine/core"
import { render, screen } from "@testing-library/react"
import { describe, expect, it, vi } from "vitest"
import SoftwareInfo from "@/components/SoftwareInfo"
import AuthLayout from "@/layout/AuthLayout"

const { SOFTWARE } = vi.hoisted(() => ({
  SOFTWARE: { version: "v1.0.0 · 0123456", source_url: "https://example.org/edc/tree/0123456", license: "AGPLv3" },
}))

vi.mock("@inertiajs/react", () => ({
  usePage: () => ({ props: { messages: {}, app: { name: "DaybrAIk", locale: "ja", environment: "dev", software: SOFTWARE } }, flash: {} }),
}))

describe("ロゴ", () => {
  it("ログイン前の画面は、帯にマークとアプリ名、カードの上に文字入りのロゴを出す", () => {
    render(
      <MantineProvider env="test">
        <AuthLayout>
          <p>中身</p>
        </AuthLayout>
      </MantineProvider>,
    )
    const mark = screen.getByTestId("brand-mark").querySelector("img")
    expect(mark?.getAttribute("src")).toBe("/brand/daybraik-mark.png")
    expect(mark?.getAttribute("alt")).toBe("") // 隣にアプリ名の文字があるため、読み上げは飾りとして飛ばす
    expect(screen.getByText("DaybrAIk")).toBeTruthy()
    const logo = screen.getByTestId("brand-logo")
    expect([logo.getAttribute("src"), logo.getAttribute("alt")]).toEqual(["/brand/daybraik-logo.png", "DaybrAIk"])
    expect(screen.getByText("中身")).toBeTruthy()
    // ソフトの版とソースの入手先（OI-D16）は、ログインの前にも出す
    expect(screen.getByTestId("software-info").textContent).toContain("DaybrAIk v1.0.0 · 0123456")
    expect(screen.getByTestId("software-info").textContent).toContain("AGPLv3")
    expect(screen.getByTestId("software-source").getAttribute("href")).toBe(SOFTWARE.source_url)
  })

  it("ソースの URL がなければ版だけ。たたんだサイドバーはリンクのアイコンだけ", () => {
    const none = { version: "0123456", source_url: null, license: null }
    const t = (key: string) => key
    const show = (software: typeof none | typeof SOFTWARE, compact: boolean) => {
      const view = render(
        <MantineProvider env="test">
          <SoftwareInfo name="DaybrAIk" software={software} t={t} compact={compact} />
        </MantineProvider>,
      )
      const found = [view.queryByTestId("software-info")?.textContent ?? null, view.queryByTestId("software-source")?.getAttribute("href") ?? null]
      view.unmount()
      return found
    }
    expect(show(none, false)).toEqual(["DaybrAIk 0123456", null])
    expect(show(none, true)).toEqual([null, null])
    expect(show(SOFTWARE, true)).toEqual([null, SOFTWARE.source_url])
    expect(show({ version: null, source_url: null, license: null } as never, false)).toEqual([null, null])
  })
})
