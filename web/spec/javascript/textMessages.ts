// 並べるときの区切りと括弧の言葉（config/locales/frontend.*.yml の common の dot・dot_wide・comma・paren・paren_open・
// paren_close。2026-12-21）。言葉をキーのまま出すテストにも入れて、画面の区切りと括弧を確かめる。
// 言葉のファイルと同じことは textMessages.test.ts が確かめる
export const TEXT_JA = {
  common: { dot: "・", dot_wide: " ・ ", comma: "、", paren: "（%{text}）", paren_open: "（", paren_close: "）" },
}

export const TEXT_EN = {
  common: { dot: ", ", dot_wide: ", ", comma: ", ", paren: " (%{text})", paren_open: " (", paren_close: ")" },
}
