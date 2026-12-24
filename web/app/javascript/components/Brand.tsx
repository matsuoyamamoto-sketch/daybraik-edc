// ロゴ（DaybrAIk。暫定、2026-12-12 のユーザーの決定）。画像は public/brand（元の画像と作り方は ../logo の README.md）
//   BrandMark: 上の帯のアプリ名の左のマーク。ネイビーの帯では濃い部分が見えにくいため、白い台座に載せる（段階 24-2 で丸から角を丸めた四角に）
//   BrandLogo: ログイン前の画面のカードの上の文字入りのロゴ
import { Box, Image } from "@mantine/core"

export function BrandMark({ size = 32 }: { size?: number }) {
  return (
    <Box
      bg="white"
      w={size}
      h={size}
      style={{ borderRadius: 8, display: "flex", alignItems: "center", justifyContent: "center", flexShrink: 0 }}
      data-testid="brand-mark"
    >
      <Image src="/brand/daybraik-mark.png" alt="" w={size - 6} h={size - 6} />
    </Box>
  )
}

export function BrandLogo({ name }: { name: string }) {
  return <Image src="/brand/daybraik-logo.png" alt={name} w={300} mx="auto" data-testid="brand-logo" />
}
