// 画面（React・Mantine・Inertia）のビルド。入口は app/javascript/inertia.tsx、出力は app/assets/builds/inertia.js・inertia.css
// （Propshaft が配る。ERB の画面の application.css と名前が重ならないように inertia にした）。
//   npm run build          … 1 回（本番は RAILS_ENV=production で縮める）
//   npm run build:watch    … 開発中。変更を見て作り直す（画面は再読み込みで反映）
import * as esbuild from "esbuild"

const watch = process.argv.includes("--watch")
const production = process.env.RAILS_ENV === "production" || process.env.NODE_ENV === "production"

const options = {
  entryPoints: { inertia: "app/javascript/inertia.tsx" },
  bundle: true,
  outdir: "app/assets/builds",
  format: "esm",
  target: ["es2022"],
  jsx: "automatic",
  sourcemap: production ? false : "linked",
  minify: production,
  legalComments: production ? "linked" : "inline",
  logLevel: "info",
  // Inertia は import.meta.env.DEV を見る（Vite の前提）。esbuild では定数にする
  define: {
    "process.env.NODE_ENV": JSON.stringify(production ? "production" : "development"),
    "import.meta.env": JSON.stringify({ DEV: false, PROD: production, SSR: false, MODE: production ? "production" : "development" }),
  },
}

if (watch) {
  const ctx = await esbuild.context(options)
  await ctx.watch()
} else {
  await esbuild.build(options)
}
