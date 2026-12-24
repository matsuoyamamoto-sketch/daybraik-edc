// ログイン・パスワード・多要素認証・OAuth の同意の画面の値（サーバの props と同じ形）
export type PasswordRules = { rules: string; min: number; max: number }

// 多要素認証の登録: QR は rqrcode が作る SVG（四角の並びだけで、利用者の文字列は入らない）。secret は手入力用に区切った表示
export type TotpEnrollment = { qr_svg: string; secret: string }

export type LinkData = { href: string; label: string }
