// 画面のテーマの色のコントラスト（WCAG 2 の相対輝度の比）。淡い字（段階 24-5）と主色（段階 24-1）が、置かれる地の上で小さな字の目安
// 4.5:1 に届くこと
import { DEFAULT_THEME } from "@mantine/core"
import { describe, expect, it } from "vitest"
import { cssVariablesResolver, DIMMED, PAGE_BACKGROUND, PRIMARY, TABLE_HEAD, theme } from "@/theme"

const luminance = (hex: string) => {
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255).map((c) => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4))
  return 0.2126 * r + 0.7152 * g + 0.0722 * b
}
const contrast = (a: string, b: string) => {
  const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x)
  return (hi + 0.05) / (lo + 0.05)
}

describe("テーマの色", () => {
  it("淡い字は明るい配色で DIMMED に置き換え、白・ページの地・表の見出しの地・開いていない Visit のカードの地の上で 4.5:1 以上", () => {
    const vars = cssVariablesResolver({ ...DEFAULT_THEME, ...theme } as typeof DEFAULT_THEME)
    expect(vars.light["--mantine-color-dimmed"]).toBe(DIMMED)
    for (const bg of ["#ffffff", PAGE_BACKGROUND, TABLE_HEAD, DEFAULT_THEME.colors.gray[0]]) expect(contrast(DIMMED, bg)).toBeGreaterThanOrEqual(4.5)
    expect(contrast(DEFAULT_THEME.colors.gray[6], TABLE_HEAD)).toBeLessThan(4.5) // 前の Mantine の既定（#868E96）は届かなかった
  })

  it("主色（ボタンの地・リンク）は白い字・白の地と 4.5:1 以上", () => {
    expect(contrast(PRIMARY, "#ffffff")).toBeGreaterThanOrEqual(4.5)
  })
})
