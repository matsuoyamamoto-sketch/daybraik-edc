// 画面の幅を決めて matchMedia を置き換える（jsdom は幅を持たない）。(min-width: Nem) と (max-width: Nem) を 1em = 16px で評価する
import { vi } from "vitest"

export function mockViewportWidth(px: number) {
  return vi.spyOn(window, "matchMedia").mockImplementation((query: string) => {
    const min = /min-width:\s*([\d.]+)em/.exec(query)
    const max = /max-width:\s*([\d.]+)em/.exec(query)
    const matches = (!min || px >= Number(min[1]) * 16) && (!max || px <= Number(max[1]) * 16) && Boolean(min || max)
    return {
      matches,
      media: query,
      onchange: null,
      addListener: () => undefined,
      removeListener: () => undefined,
      addEventListener: () => undefined,
      removeEventListener: () => undefined,
      dispatchEvent: () => false,
    } as MediaQueryList
  })
}
