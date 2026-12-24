// 画面の文言の置き換え（app/javascript/lib/i18n.ts）: Rails と同じ %{name}。名前に数字を含むもの（アーカイブの満了前の通知の d180・d30）も
import { describe, expect, it } from "vitest"
import { translate } from "@/lib/i18n"

const messages = {
  greeting: "%{name} の件数は %{count} 件",
  notices: "180 日前: %{d180} ／ 30 日前: %{d30}",
  items: { zero: "ありません", one: "%{count} item", other: "%{count} items" },
}

describe("translate", () => {
  it("名前を値に置き換え、値がなければ空にする", () => {
    expect(translate(messages, "greeting", { name: "001", count: 3 })).toBe("001 の件数は 3 件")
    expect(translate(messages, "greeting", { count: 3 })).toBe(" の件数は 3 件")
  })

  it("数字を含む名前も置き換える", () => {
    expect(translate(messages, "notices", { d180: "まだ", d30: "まだ" })).toBe("180 日前: まだ ／ 30 日前: まだ")
  })

  it("count で形を選び、ない鍵は鍵のまま返す", () => {
    expect(translate(messages, "items", { count: 0 })).toBe("ありません")
    expect(translate(messages, "items", { count: 1 })).toBe("1 item")
    expect(translate(messages, "items", { count: 2 })).toBe("2 items")
    expect(translate(messages, "nothing.here")).toBe("nothing.here")
  })
})
