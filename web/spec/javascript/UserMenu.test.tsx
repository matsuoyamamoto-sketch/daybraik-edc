// ヘッダーの利用者のメニュー（段階 24-2）: ログイン ID・アカウント・MCP の接続（MCP を使える人だけ）・ログアウト（フォームを送る）
import { MantineProvider } from "@mantine/core"
import { fireEvent, render, screen } from "@testing-library/react"
import { afterEach, describe, expect, it, vi } from "vitest"
import UserMenu from "@/components/UserMenu"
import { translate, type Translate } from "@/lib/i18n"

const messages = {
  nav: { account: "アカウント", connections: "MCP の接続" },
  layout: { logout: "ログアウト", user_menu: "利用者のメニュー", login_id: "ログイン ID %{login}" },
}
const t: Translate = (key, vars) => translate(messages, key, vars)

const wrap = (connections: string | null) =>
  render(
    <MantineProvider env="test">
      <UserMenu user={{ name: "山田 花子", login: "hanako", menu: { account: "/account", connections } }} logoutPath="/logout" t={t} />
    </MantineProvider>,
  )

afterEach(() => vi.restoreAllMocks())

describe("利用者のメニュー", () => {
  it("押すとログイン ID・アカウント・MCP の接続・ログアウトを出す", () => {
    wrap("/connections")
    fireEvent.click(screen.getByRole("button", { name: "利用者のメニュー" }))
    expect(screen.getByRole("menu").textContent).toContain("ログイン ID hanako")
    expect(screen.getByRole("menuitem", { name: "アカウント" }).getAttribute("href")).toBe("/account")
    expect(screen.getByRole("menuitem", { name: "MCP の接続" }).getAttribute("href")).toBe("/connections")
    expect(screen.getByRole("menuitem", { name: "ログアウト" })).toBeTruthy()
  })

  it("MCP を使えない人には MCP の接続を出さない", () => {
    wrap(null)
    fireEvent.click(screen.getByRole("button", { name: "利用者のメニュー" }))
    expect(screen.queryByRole("menuitem", { name: "MCP の接続" })).toBeNull()
  })

  it("ログアウトはログアウトのフォーム（DELETE）を送る", () => {
    const submit = vi.spyOn(HTMLFormElement.prototype, "requestSubmit").mockImplementation(function (this: HTMLFormElement) {
      expect(this.getAttribute("action")).toBe("/logout")
      expect((this.elements.namedItem("_method") as HTMLInputElement).value).toBe("delete")
    })
    wrap(null)
    fireEvent.click(screen.getByRole("button", { name: "利用者のメニュー" }))
    fireEvent.click(screen.getByRole("menuitem", { name: "ログアウト" }))
    expect(submit).toHaveBeenCalledTimes(1)
  })
})
