// 画面のテーマ（UI のルール 2026-12-07: ロゴのディープネイビー × シアン）
//   プライマリ: cyan。見出し・ヘッダー・重要なボタン: navy（#16325B）。背景 #F8FAFC、カードは白
// 段階 24-1（2026-12-21 のユーザーの選択）: 主色の cyan を濃い段（#0B7285。白い字とのコントラスト 5.6:1、前の #15AABF は 2.8:1）にし、
//   カード・表の枠線を淡く（#E2E8F0）、表の見出しに淡い地、カードにごく薄い影、フォントは Windows で Yu Gothic UI をメイリオより先に、
//   表の数字は等幅。見出しは 3 段（ページ: order 2、カード: order 3・h4 の大きさ、カードの中の小見出し: order 4・h5 の大きさ）
// 段階 24-5（2026-12-21 のユーザーの選択）: 淡い字（c="dimmed"）を Mantine の既定の #868E96（白の上で 3.3:1、表の見出しの地の上で 3.0:1）
//   から、小さな字の目安 4.5:1 に届く #5F6B7A（白の上で 5.4:1、表の見出しの地の上で 5.0:1）にした
import { createTheme, type CSSVariablesResolver, type MantineColorsTuple } from "@mantine/core"

// navy[6] が #16325B（Mantine は明るい配色で 6 番を使う）
const navy: MantineColorsTuple = [
  "#eef3f9",
  "#d8e2ef",
  "#aec2de",
  "#82a0cc",
  "#5d84bd",
  "#4572b4",
  "#16325b",
  "#122a4d",
  "#0e2240",
  "#0a1a32",
]

// cyan: 6 番（ボタンの地・リンク・枠のボタンの字）を Mantine の cyan の 9 番（#0B7285）に。0〜3 番（淡い地）は Mantine のまま、
// 7 番（押す前に重ねたとき）・9 番（淡いバッジの字）はそれより濃く
const cyan: MantineColorsTuple = [
  "#e3fafc",
  "#c5f6fa",
  "#99e9f2",
  "#66d9e8",
  "#22b8cf",
  "#0c8599",
  "#0b7285",
  "#0a6474",
  "#085463",
  "#064552",
]

export const NAVY = "#16325b"
export const PAGE_BACKGROUND = "#f8fafc"
// 非盲検の画面のヘッダー（DS-09 12 章。盲検の画面と取り違えないよう、ネイビーと離れた濃いオレンジ。白い字とのコントラスト 5.2:1）
export const UNBLINDED = "#c2410c"
// カード・表の枠線（Mantine の既定の灰色 #DEE2E6 より淡い）と、表の見出しの地（styles/app.css の --edc-table-head）
export const BORDER = "#e2e8f0"
export const TABLE_HEAD = "#f1f5f9"
// 主色（読み込み中の帯など、色の値を直に要るところ）
export const PRIMARY = cyan[6]
// 淡い字（説明・補助の行・0 件の文など。Mantine の --mantine-color-dimmed を明るい配色で置き換える）
export const DIMMED = "#5f6b7a"

// 英数字は Segoe UI など、日本語は Mac はヒラギノ、Windows は Yu Gothic UI（なければメイリオ）、Linux は Noto Sans JP
const FONT_FAMILY =
  '-apple-system, BlinkMacSystemFont, "Segoe UI", "Hiragino Sans", "Hiragino Kaku Gothic ProN", "Yu Gothic UI", Meiryo, "Noto Sans JP", sans-serif'

export const theme = createTheme({
  primaryColor: "cyan",
  colors: { navy, cyan },
  fontFamily: FONT_FAMILY,
  headings: { fontFamily: FONT_FAMILY, fontWeight: "700" },
  defaultRadius: "sm",
  components: {
    Title: { defaultProps: { c: "navy.6" } },
    Badge: { defaultProps: { variant: "light", radius: "sm" } },
    Card: { defaultProps: { withBorder: true, radius: "md", padding: "lg", bg: "white", shadow: "xs" }, styles: { root: { "--paper-border-color": BORDER } } },
    Paper: { defaultProps: { bg: "white" }, styles: { root: { "--paper-border-color": BORDER } } },
    Table: { defaultProps: { borderColor: BORDER, tabularNums: true } },
  },
})

// MantineProvider の cssVariablesResolver: styles/app.css が使う色（ページの地・表の見出しの地・枠線）を CSS の変数にする。
// 色の値は上の定数だけに書く（app.css に同じ値を二重に書かない）。明るい配色の淡い字（DIMMED）もここで置き換える
export const cssVariablesResolver: CSSVariablesResolver = () => ({
  variables: { "--edc-page-background": PAGE_BACKGROUND, "--edc-table-head": TABLE_HEAD, "--edc-border": BORDER },
  light: { "--mantine-color-dimmed": DIMMED },
  dark: {},
})
