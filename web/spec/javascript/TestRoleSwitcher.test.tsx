// テスト用の役（UAT・開発。DS-01 5.7）のヘッダーのボタンと帯を jsdom で描画する: 選択肢がなければボタンを出さない、
// 切り替えている役を初めから選んでおき、押すと施設とロールを送る、帯はいまの役と「やめる」（DELETE）を出す
import { MantineProvider } from "@mantine/core"
import { fireEvent, render, screen } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"
import type { TestRole } from "@/types"

const { post, del } = vi.hoisted(() => ({ post: vi.fn(), del: vi.fn() }))
vi.mock("@inertiajs/react", () => ({ router: { post, delete: del } }))

import { TestRoleBanner, TestRoleSwitcher } from "@/components/TestRoleSwitcher"
import { translate, type Translate } from "@/lib/i18n"
import { TEXT_EN, TEXT_JA } from "./textMessages"

const messages = {
  ...TEXT_JA,
  test_role: {
    button: "テスト用の役",
    title: "テスト用の役に切り替える",
    help: "説明",
    site: "施設",
    role: "ロール",
    switch: "この役に切り替える",
    banner: "テスト用の役: 施設 %{site}（%{site_name}）の %{role}（%{role_name}）",
    end: "テスト用の役をやめる",
  },
}
const t: Translate = (key, vars) => translate(messages, key, vars)
const wrap = (node: ReactNode) => render(<MantineProvider env="test">{node}</MantineProvider>)

const sw = {
  url: "/studies/3/test_role",
  sites: [{ id: 11, code: "T01", name: "テスト施設 T01" }, { id: 12, code: "T02", name: "テスト施設 T02" }],
  roles: [{ id: 21, code: "PI", name: "責任医師" }, { id: 22, code: "CRC", name: "CRC" }],
}
const active = { site: "T02", site_name: "テスト施設 T02", role: "CRC", role_name: "CRC", study_id: 3, site_id: 12, role_id: 22 }
const testRole = (extra: Partial<TestRole> = {}): TestRole => ({ active: null, end_url: "/test_role", switch: sw, ...extra })

beforeEach(() => {
  post.mockReset()
  del.mockReset()
})

describe("テスト用の役のボタン", () => {
  it("この試験の選択肢がなければ出さない", () => {
    wrap(<TestRoleSwitcher testRole={testRole({ switch: null, active })} t={t} />)
    expect(screen.queryByTestId("test-role-button")).toBeNull()
  })

  it("選ぶまでは切り替えられない", () => {
    wrap(<TestRoleSwitcher testRole={testRole()} t={t} />)
    fireEvent.click(screen.getByTestId("test-role-button"))
    expect(screen.getByRole("button", { name: "この役に切り替える" }).hasAttribute("disabled")).toBe(true)
  })

  it("切り替えている役を初めから選んでおき、押すと施設とロールを送る", () => {
    wrap(<TestRoleSwitcher testRole={testRole({ active })} t={t} />)
    fireEvent.click(screen.getByTestId("test-role-button"))
    expect(screen.getByDisplayValue("T02（テスト施設 T02）")).toBeTruthy()
    expect(screen.getByDisplayValue("CRC（CRC）")).toBeTruthy()
    fireEvent.click(screen.getByRole("button", { name: "この役に切り替える" }))
    expect(post).toHaveBeenCalledWith("/studies/3/test_role", { site_id: "12", role_id: "22" }, expect.anything())
  })

  it("英語の画面では施設とロールの名前を半角の括弧で添える（2026-12-21）", () => {
    const en: Translate = (key, vars) => translate({ ...messages, ...TEXT_EN }, key, vars)
    wrap(<TestRoleSwitcher testRole={testRole({ active })} t={en} />)
    fireEvent.click(screen.getByTestId("test-role-button"))
    expect(screen.getByDisplayValue("T02 (テスト施設 T02)")).toBeTruthy()
    expect(screen.getByDisplayValue("CRC (CRC)")).toBeTruthy()
  })
})

describe("テスト用の役の帯", () => {
  it("切り替えていなければ出さない", () => {
    wrap(<TestRoleBanner testRole={testRole()} t={t} />)
    expect(screen.queryByTestId("test-role-banner")).toBeNull()
  })

  it("いまの役を出し、「やめる」で DELETE を送る", () => {
    wrap(<TestRoleBanner testRole={testRole({ active })} t={t} />)
    expect(screen.getByTestId("test-role-banner").textContent).toContain("テスト用の役: 施設 T02（テスト施設 T02）の CRC（CRC）")
    fireEvent.click(screen.getByRole("button", { name: "テスト用の役をやめる" }))
    expect(del).toHaveBeenCalledWith("/test_role", expect.anything())
  })
})
