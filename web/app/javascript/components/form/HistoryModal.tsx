// 値の履歴（DS-05 6.2、URS-AUD。監査証跡の item_data.create・update を項目ごとに）
import { Alert, Loader, Modal, Table, Text } from "@mantine/core"
import { useEffect, useState } from "react"
import { reasonLabel } from "@/lib/auditReason"
import { useT } from "@/lib/i18n"
import type { HistoryEvent } from "@/types/data_capture"

export type HistoryTarget = { group: string; row: number; item: string; label: string }

export function HistoryModal({ url, target, onClose }: { url: string; target: HistoryTarget | null; onClose: () => void }) {
  const t = useT()
  const [events, setEvents] = useState<HistoryEvent[] | null>(null)
  const [failed, setFailed] = useState(false)

  useEffect(() => {
    if (!target) return
    const controller = new AbortController()
    setEvents(null)
    setFailed(false)
    const query = new URLSearchParams({ group: target.group, row: String(target.row), item: target.item })
    fetch(`${url}?${query.toString()}`, { headers: { Accept: "application/json" }, credentials: "same-origin", signal: controller.signal })
      .then((r) => (r.ok ? r.json() : Promise.reject(new Error(String(r.status)))))
      .then((body: { events: HistoryEvent[] }) => setEvents(body.events))
      .catch((e: unknown) => {
        if (!(e instanceof DOMException && e.name === "AbortError")) setFailed(true)
      })
    return () => controller.abort()
  }, [url, target])

  const show = (v: HistoryEvent["new_value"]) => {
    if (!v) return "-"
    if (v.state === "not_done") return t("form.not_done_value")
    return v.value ?? t("form.empty_value")
  }

  return (
    <Modal opened={target !== null} onClose={onClose} title={t("form.history_title", { item: target?.label ?? "" })} size="xl" centered>
      {failed && <Alert color="red" variant="light">{t("form.eval_failed")}</Alert>}
      {!failed && events === null && <Loader size="sm" />}
      {events?.length === 0 && <Text c="dimmed">{t("form.history_empty")}</Text>}
      {events && events.length > 0 && (
        <Table striped verticalSpacing="xs" data-testid="history-table">
          <Table.Thead>
            <Table.Tr>
              <Table.Th>{t("form.history_at")}</Table.Th>
              <Table.Th>{t("form.history_user")}</Table.Th>
              <Table.Th>{t("form.history_value")}</Table.Th>
              <Table.Th>{t("form.history_reason")}</Table.Th>
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {events.map((e, i) => (
              <Table.Tr key={i}>
                <Table.Td className="edc-num">{new Date(e.at).toLocaleString()}</Table.Td>
                <Table.Td>
                  {e.login}
                  <Text size="xs" c="dimmed">
                    {t(`form.history_origin.${e.origin}`)}
                  </Text>
                </Table.Td>
                <Table.Td className="edc-num">
                  {e.old_value && (
                    <Text span td="line-through" c="dimmed" mr={6}>
                      {show(e.old_value)}
                    </Text>
                  )}
                  {show(e.new_value)}
                </Table.Td>
                <Table.Td>{reasonLabel(e.action, e.reason, t) ?? "-"}</Table.Td>
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      )}
    </Modal>
  )
}
