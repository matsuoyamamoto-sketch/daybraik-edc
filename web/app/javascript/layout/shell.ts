// 画面の枠（AppLayout）が中の画面に渡すもの（段階 24-4）: ヘッダーの高さと、サイドバーをアイコンの列にたたんでいるか
import { createContext, useContext } from "react"

// ヘッダーの高さ（px）。クエリの窓はこの下から開く
export const HEADER_HEIGHT = 56

// 右から開く窓（Drawer。重ねの幕なし）の styles: ヘッダーの下から開き（ヘッダーの環境の印・利用者のメニューを隠さない）、題は太字。
// クエリの窓（段階 24-4）と、監査証跡・アクセスログ・MCP の plan・AI の下書き・版の詳細の編集・AI の変更の窓（段階 24-5）
export const SIDE_PANEL_STYLES = { title: { fontWeight: 700 }, inner: { top: HEADER_HEIGHT } }

// サイドバーをアイコンの列（幅 64px）にたたんでいるか。AppLayout の外（テスト・ログイン前の画面）では広げている扱い
export const NavRailContext = createContext(false)

export function useNavRail(): boolean {
  return useContext(NavRailContext)
}
