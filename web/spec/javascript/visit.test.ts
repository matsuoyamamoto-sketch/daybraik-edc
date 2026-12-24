// 送信の後に入力を残すかどうか（lock_version のある画面。失敗のときだけ残し、成功では新しい値で作り直す）
import type { Page } from "@inertiajs/core"
import { describe, expect, it } from "vitest"
import { keepInputOnFailure } from "@/lib/visit"

const page = (flash: Record<string, string> | undefined) => ({ flash }) as unknown as Page

describe("keepInputOnFailure", () => {
  it("失敗（alert）のときだけ入力を残す", () => {
    expect(keepInputOnFailure(page({ alert: "ほかの人が先に変更しました。" }))).toBe(true)
    expect(keepInputOnFailure(page({ notice: "変更しました。" }))).toBe(false)
    expect(keepInputOnFailure(page(undefined))).toBe(false)
  })
})
