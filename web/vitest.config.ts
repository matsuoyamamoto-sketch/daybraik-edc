// 画面の部品のテスト（ブラウザなし。jsdom）。実ブラウザの通しのテストは Playwright（playwright.config.ts）
import { fileURLToPath } from "node:url"
import { defineConfig } from "vitest/config"

export default defineConfig({
  resolve: { alias: { "@": fileURLToPath(new URL("./app/javascript", import.meta.url)) } },
  test: {
    environment: "jsdom",
    globals: true,
    include: ["spec/javascript/**/*.test.{ts,tsx}"],
    setupFiles: ["spec/javascript/setup.ts"],
    css: false,
  },
})
