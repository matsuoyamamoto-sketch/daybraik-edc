// 検査の警告を、今回の変更で増えた警告（開いて出す）と、前の改訂からある警告（閉じてまとめ、押すと開く）に分けて出す。
// 画面編集の確かめの窓と取り込みの確認画面で、差分を押し出さないように（2026-12-12 のユーザーの選択。情報（OK など）は出さない）
import { Accordion, Code, List } from "@mantine/core"
import MessageList, { type SpecMessage } from "@/components/MessageList"
import { useT } from "@/lib/i18n"

export type WarningGroupsData = { new: SpecMessage[]; existing: SpecMessage[]; base: boolean }

export default function WarningGroups({ warnings }: { warnings: WarningGroupsData }) {
  const t = useT()
  return (
    <>
      <MessageList
        tone="warning"
        title={t(warnings.base ? "study_build.warnings.new" : "study_build.warnings.all", { count: warnings.new.length })}
        messages={warnings.new}
      />
      {warnings.existing.length > 0 && (
        <Accordion variant="contained" data-testid="spec-warnings-existing">
          <Accordion.Item value="existing">
            <Accordion.Control data-testid="spec-warnings-existing-toggle">
              {t("study_build.warnings.existing", { count: warnings.existing.length })}
            </Accordion.Control>
            <Accordion.Panel>
              <List size="sm" spacing={4}>
                {warnings.existing.map((m, i) => (
                  <List.Item key={`${m.path}-${i}`}>
                    <Code>{m.path}</Code> {m.message}
                  </List.Item>
                ))}
              </List>
            </Accordion.Panel>
          </Accordion.Item>
        </Accordion>
      )}
    </>
  )
}
