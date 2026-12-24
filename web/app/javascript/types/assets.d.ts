// CSS の読み込み（esbuild が inertia.css にまとめる）。import を持たないファイル（全体の宣言）に置く
declare module "*.module.css" {
  const classes: { readonly [key: string]: string }
  export default classes
}

declare module "*.css"
