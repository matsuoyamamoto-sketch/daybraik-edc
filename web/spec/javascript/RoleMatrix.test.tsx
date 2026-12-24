// 試験のロールの表（components/RoleMatrix）: 横にロールのコード、縦に権限の説明（区分ごと）、持つ権限に○
import { MantineProvider } from "@mantine/core"
import { render, screen, within } from "@testing-library/react"
import { describe, expect, it, vi } from "vitest"

vi.mock("@inertiajs/react", async () => {
  const { TEXT_JA } = await vi.importActual<typeof import("./textMessages")>("./textMessages")
  return { usePage: () => ({ props: { messages: { ...TEXT_JA, studies: { show: { role_permissions: "権限", role_has: "あり" } } } } }) }
})

import RoleMatrix, { type MatrixRole, type PermissionGroup } from "@/components/RoleMatrix"

const roles: MatrixRole[] = [
  { code: "CRC", name: "臨床研究コーディネーター", flags: ["施設単位"], permissions: ["study.read", "data.entry"], active: true },
  { code: "DM", name: "データマネージャー", flags: [], permissions: ["study.read", "spec.define"], active: true },
  { code: "OLD", name: "旧ロール", flags: ["使用終了"], permissions: ["study.read"], active: false },
]
const groups: PermissionGroup[] = [
  { key: "data", label: "データ", permissions: [{ code: "study.read", label: "試験の情報・定義を見る" }, { code: "data.entry", label: "症例の登録・データの入力" }] },
  { key: "export", label: "エクスポート", permissions: [{ code: "export.identifiable", label: "識別情報を含めてエクスポートする" }] },
  { key: "build", label: "試験の構築・公開", permissions: [{ code: "spec.define", label: "試験定義を作る・変える" }] },
]

const marks = (permission: string) => {
  const row = document.querySelector(`[data-permission="${permission}"]`) as HTMLElement
  return Array.from(row.querySelectorAll("[data-role]")).map((cell) => `${cell.getAttribute("data-role")}:${cell.textContent === "○あり" ? "○" : ""}`)
}

describe("RoleMatrix", () => {
  it("横にロールのコード、縦に区分ごとの権限の説明を並べ、持つ権限に○を付ける", () => {
    render(
      <MantineProvider env="test">
        <RoleMatrix roles={roles} groups={groups} />
      </MantineProvider>,
    )
    const table = screen.getByTestId("role-matrix")
    const headers = within(table).getAllByRole("columnheader").map((h) => h.textContent)
    // コードだけを見せ、名前と区分は読み上げ（とマウスを乗せたとき）に渡す
    expect(headers).toEqual(["権限", "CRC臨床研究コーディネーター・施設単位", "DMデータマネージャー", "OLD旧ロール・使用終了"])
    expect(within(table).getByText("データ")).toBeTruthy()
    expect(within(table).getByText("症例の登録・データの入力")).toBeTruthy()
    expect(marks("study.read")).toEqual(["CRC:○", "DM:○", "OLD:○"])
    expect(marks("data.entry")).toEqual(["CRC:○", "DM:", "OLD:"])
    expect(marks("spec.define")).toEqual(["CRC:", "DM:○", "OLD:"])
    // どのロールも持たない権限も行は出す（○なし）
    expect(marks("export.identifiable")).toEqual(["CRC:", "DM:", "OLD:"])
    // 区分の行は、区分の名前の後に権限の行が続く
    const rows = within(table).getAllByRole("row").map((r) => r.getAttribute("data-permission") ?? r.textContent)
    expect(rows).toEqual(["権限CRC臨床研究コーディネーター・施設単位DMデータマネージャーOLD旧ロール・使用終了", "データ", "study.read", "data.entry",
                          "エクスポート", "export.identifiable", "試験の構築・公開", "spec.define"])
  })
})
