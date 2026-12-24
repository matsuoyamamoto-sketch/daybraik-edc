// 画面（React・Mantine）の入口。Rails の Inertia の画面（layouts/inertia.html.erb）だけが読む
import "@mantine/core/styles.css"
import "@mantine/dates/styles.css"
import "@mantine/notifications/styles.css"
import "./styles/app.css"
import "dayjs/locale/ja"
import { createInertiaApp } from "@inertiajs/react"
import { MantineProvider } from "@mantine/core"
import { DatesProvider } from "@mantine/dates"
import { ModalsProvider } from "@mantine/modals"
import { Notifications } from "@mantine/notifications"
import { StrictMode } from "react"
import { createRoot } from "react-dom/client"
import AppLayout from "./layout/AppLayout"
import { translate } from "./lib/i18n"
import { makeResolvePage } from "./lib/resolvePage"
import { pages } from "./pages"
import { cssVariablesResolver, PRIMARY, theme } from "./theme"
import type { Messages } from "./types"

void createInertiaApp({
  // 知らない画面（前のプログラムのまま動いているとき）は、その画面をまるごと 1 回読み直す（lib/resolvePage.ts）
  resolve: makeResolvePage(pages),
  layout: () => AppLayout,
  // タブの題: 画面の見出し（PageHeader の Head）とアプリ名。見出しのない画面はアプリ名だけ
  title: (title) => {
    const app = document.querySelector('meta[name="application-name"]')?.getAttribute("content") ?? "DaybrAIk"
    return title ? `${title} | ${app}` : app
  },
  setup({ el, App, props }) {
    const locale = (props.initialPage.props.app?.locale as string | undefined) ?? "ja"
    // 確認の窓の既定のボタン（窓ごとに文言を渡さないとき。利用者の言語。段階 24-1）
    const messages = (props.initialPage.props.messages ?? {}) as Messages
    const modalLabels = { confirm: translate(messages, "common.ok"), cancel: translate(messages, "common.cancel") }
    createRoot(el).render(
      <StrictMode>
        <MantineProvider theme={theme} cssVariablesResolver={cssVariablesResolver} defaultColorScheme="light">
          <DatesProvider settings={{ locale, firstDayOfWeek: 0 }}>
            <ModalsProvider labels={modalLabels}>
              <Notifications position="top-right" />
              <App {...props} />
            </ModalsProvider>
          </DatesProvider>
        </MantineProvider>
      </StrictMode>,
    )
  },
  progress: { color: PRIMARY, delay: 250 },
  dev: false,
})
