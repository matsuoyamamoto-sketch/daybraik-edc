// 監査証跡・アクセスログのタブの「出力」（DS-12 決定 18。15-6）: 今の絞り込み（並びを除く。適用したもの）のまま、形式・ラベルの言語・
// 文字コード（CSV を選んだときだけ）・identifiable を選んで依頼する。依頼すると出力の一覧（試験は出力の画面、全体は「出力」のタブ）へ移る
import { router } from "@inertiajs/react"
import { Button, Checkbox, Group, Modal, SegmentedControl, Stack, Text } from "@mantine/core"
import { IconFileExport } from "@tabler/icons-react"
import { useState } from "react"
import { useT } from "@/lib/i18n"
import type { AuditExport } from "@/types/exports"

export default function AuditExportButton({ exp, filters }: { exp: AuditExport; filters: Record<string, string> }) {
  const t = useT()
  const [opened, setOpened] = useState(false)
  const [formats, setFormats] = useState<string[]>(["csv"])
  const [lang, setLang] = useState(exp.defaults.label_lang)
  const [encoding, setEncoding] = useState(exp.defaults.encoding)
  const [identifiable, setIdentifiable] = useState(false)
  const [sending, setSending] = useState(false)
  const shown = Object.entries(filters).filter(([k, v]) => k !== "order" && v !== "")

  const submit = () => {
    const options: Record<string, string> = { label_lang: lang, ...Object.fromEntries(shown) }
    if (formats.includes("csv")) options.encoding = encoding
    setSending(true)
    router.post(
      exp.url,
      { kind: exp.kind, formats, options, include_identifiable: exp.can_identifiable && identifiable },
      { onFinish: () => setSending(false) },
    )
  }

  return (
    <>
      <Button variant="default" leftSection={<IconFileExport size={16} />} onClick={() => setOpened(true)} data-testid="audit-export">
        {t("exports.audit_export.button")}
      </Button>
      <Modal opened={opened} onClose={() => setOpened(false)} title={t("exports.audit_export.title")} size="lg">
        <Stack gap="sm">
          <Text size="sm" c="dimmed">
            {t("exports.audit_export.help")} {t("exports.record_help")}
          </Text>
          <div>
            <Text size="sm" fw={500}>
              {t("exports.audit_export.filters")}
            </Text>
            <Text size="sm" data-testid="audit-export-filters">
              {shown.length === 0
                ? t("exports.audit_export.no_filters")
                : shown.map(([k, v]) => t("exports.filter_condition", { label: t(`exports.filters.${k}`), value: v })).join(t("exports.separator"))}
            </Text>
          </div>
          <Group gap="xl" align="flex-start">
            <Stack gap={4}>
              <Text size="sm" fw={500}>
                {t("exports.format")}
              </Text>
              <Checkbox.Group value={formats} onChange={setFormats}>
                <Group gap="md" mt={6}>
                  {exp.formats.map((f) => (
                    <Checkbox key={f.value} value={f.value} label={f.label} data-testid={`audit-export-format-${f.value}`} />
                  ))}
                </Group>
              </Checkbox.Group>
            </Stack>
            {formats.includes("csv") && (
              <Stack gap={4}>
                <Text size="sm" fw={500}>
                  {t("exports.encoding")}
                </Text>
                <SegmentedControl data={exp.encodings} value={encoding} onChange={setEncoding} data-testid="audit-export-encoding" />
              </Stack>
            )}
            <Stack gap={4}>
              <Text size="sm" fw={500}>
                {t("exports.label_lang")}
              </Text>
              <SegmentedControl data={exp.langs} value={lang} onChange={setLang} data-testid="audit-export-lang" />
            </Stack>
          </Group>
          {exp.can_identifiable && (
            <Checkbox
              label={t("exports.identifiable")}
              description={t("exports.identifiable_help")}
              checked={identifiable}
              onChange={(e) => setIdentifiable(e.currentTarget.checked)}
              data-testid="audit-export-identifiable"
            />
          )}
          <Group justify="flex-end">
            <Button leftSection={<IconFileExport size={16} />} onClick={submit} loading={sending} disabled={formats.length === 0} data-testid="audit-export-submit">
              {t("exports.audit_export.submit")}
            </Button>
          </Group>
        </Stack>
      </Modal>
    </>
  )
}
