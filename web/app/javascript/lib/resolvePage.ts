// 画面の名前から画面の部品を引く（createInertiaApp の resolve）。
// 画面のプログラム（inertia.js）を作り直した後も、前のプログラムのまま動いているブラウザがある。サーバは版の番号の食い違いを
// 画面の移動（GET）でだけ確かめて 409 でまるごと読み直させ、ブラウザはどの応答（ログインの送信の POST も）からも版の番号を
// 受け取る。作り直しの後の最初の操作が送信だと、前のプログラムが新しい版の番号を持ったまま動き続け、新しい画面の名前を知らずに
// 止まる（2026-12-18、時間切れのログインの画面を開いたまま翌日ログインして「医療機関の辞書」が開かなかった）。
// 知らない画面は、その画面の URL をまるごと 1 回読み直して新しいプログラムを読む。読み直しても知らなければ（画面の一覧の漏れ）
// 誤りにする（同じ画面で読み直しを繰り返さない）
import type { ComponentType } from "react"

// 読み直した画面の名前（タブごと）。読み直した後に画面が引けたら消す
export const RELOADED_KEY = "edc:reloaded-for-page"

type Store = Pick<Storage, "getItem" | "setItem" | "removeItem">
export type ResolveEnv = { storage: () => Store | null; load: (url: string) => void }

const browser: ResolveEnv = {
  storage: () => {
    try {
      return window.sessionStorage
    } catch {
      return null // 使えないブラウザでは読み直さない（繰り返しを止められないため）
    }
  },
  load: (url) => window.location.assign(url),
}

// 画面ごとに props の型が違う（pages/index.ts と同じ）
// eslint-disable-next-line @typescript-eslint/no-explicit-any
type Pages = Record<string, ComponentType<any>>

export function makeResolvePage(pages: Pages, env: ResolveEnv = browser) {
  return (name: string, page?: { url: string }): Pages[string] | Promise<never> => {
    const store = env.storage()
    const component = pages[name]
    if (component) {
      store?.removeItem(RELOADED_KEY)
      return component
    }
    if (store && page && store.getItem(RELOADED_KEY) !== name) {
      store.setItem(RELOADED_KEY, name)
      env.load(page.url)
      return new Promise<never>(() => {}) // 読み直すまで今の画面のまま
    }
    throw new Error(`画面 ${name} がありません（app/javascript/pages/index.ts）`)
  }
}
