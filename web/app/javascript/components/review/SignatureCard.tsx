// 責任医師の署名のカード（DS-10 4 章。ユーザーの決定 2026-12-09）。状態・署名者・日時（施設の時間帯）・意味、無効になった署名の
// 履歴と「署名する」。症例単位の試験は症例の詳細に、フォーム単位の試験は forms のフォームの画面に出す
import { Link } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Collapse, Group, List, Stack, Table, Text, Title } from "@mantine/core"
import { IconAlertTriangle, IconHistory, IconSignature } from "@tabler/icons-react"
import { useState } from "react"
import SignDialog from "@/components/review/SignDialog"
import { useT } from "@/lib/i18n"
import type { SignatureCard as Card_ } from "@/types/review"

const STATUS_COLORS = { signed: "indigo", invalidated: "orange", unsigned: "gray" } as const

type Props = { card: Card_; signUrl: string; firstReauth: boolean; title?: string }

export default function SignatureCard({ card, signUrl, firstReauth, title }: Props) {
  const t = useT()
  const [open, setOpen] = useState(false)
  const [showHistory, setShowHistory] = useState(false)
  const past = card.history.filter((h) => !h.valid)

  const notes = (
    <Stack gap={6}>
      {card.open_queries > 0 && (
        <Alert color="orange" variant="light" py={6} icon={<IconAlertTriangle size={16} />} data-testid="sign-note-queries">
          {t("signatures.card.open_queries", { n: card.open_queries })}
        </Alert>
      )}
      {card.missing.length > 0 && (
        <Alert color="yellow" variant="light" py={6} icon={<IconAlertTriangle size={16} />} data-testid="sign-note-missing">
          {t("signatures.card.missing", { n: card.missing.length })}
        </Alert>
      )}
    </Stack>
  )

  return (
    <Card withBorder data-testid="signature-card">
      <Group justify="space-between" mb="xs">
        <Group gap="sm">
          <IconSignature size={20} />
          <Title order={3} size="h4">{title ?? t("signatures.card.title")}</Title>
          <Badge variant="light" color={STATUS_COLORS[card.status]} data-testid="signature-status">
            {t(`signatures.statuses.${card.status}`)}
          </Badge>
        </Group>
        {card.permitted && (
          <Button
            color="indigo"
            leftSection={<IconSignature size={16} />}
            disabled={!card.can_sign}
            onClick={() => setOpen(true)}
            data-testid="signature-sign"
          >
            {card.status === "invalidated" ? t("signatures.card.resign") : t("signatures.card.sign")}
          </Button>
        )}
      </Group>

      {card.current ? (
        <Text size="sm" data-testid="signature-current">
          {t("signatures.card.signed_by", { name: card.current.signer_name, at: card.current.signed_at })}
          {card.current.batch > 1 && (
            <Text span c="dimmed" size="xs" ml="xs">
              {t("signatures.card.batch", { n: card.current.batch })}
            </Text>
          )}
        </Text>
      ) : (
        <Text size="sm" c="dimmed">
          {card.status === "invalidated" ? t("signatures.card.invalidated_note") : t("signatures.card.unsigned_note")}
        </Text>
      )}
      {card.current && (
        <Text size="xs" c="dimmed" mt={4}>
          {card.meaning}
        </Text>
      )}

      {card.permitted && card.blockers.filter((b) => b !== "signed").length > 0 && (
        <Stack gap={4} mt="sm" data-testid="signature-blockers">
          {card.blockers
            .filter((b) => b !== "signed")
            .map((b) => (
              <Text key={b} size="sm" c="orange.8">
                {t(`signatures.blockers.${b}`)}
              </Text>
            ))}
          {card.incomplete.length > 0 && (
            <List size="sm">
              {card.incomplete.slice(0, 10).map((f) => (
                <List.Item key={f.href}>
                  <Anchor component={Link} href={f.href} size="sm">
                    {f.label}
                  </Anchor>
                </List.Item>
              ))}
            </List>
          )}
        </Stack>
      )}
      {card.frozen && (
        <Text size="xs" c="dimmed" mt="xs">
          {t("signatures.card.frozen_note")}
        </Text>
      )}

      {past.length > 0 && (
        <>
          <Button variant="subtle" size="compact-sm" color="gray" mt="sm" leftSection={<IconHistory size={14} />} onClick={() => setShowHistory((v) => !v)} w="fit-content">
            {t("signatures.card.history", { n: past.length })}
          </Button>
          <Collapse expanded={showHistory}>
            <Table fz="sm" mt="xs" data-testid="signature-history">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>{t("signatures.card.col_signer")}</Table.Th>
                  <Table.Th>{t("signatures.card.col_signed_at")}</Table.Th>
                  <Table.Th>{t("signatures.card.col_invalidated_at")}</Table.Th>
                  <Table.Th>{t("signatures.card.col_reason")}</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {past.map((h) => (
                  <Table.Tr key={h.id}>
                    <Table.Td>{h.signer_name}</Table.Td>
                    <Table.Td className="edc-num">{h.signed_at}</Table.Td>
                    <Table.Td className="edc-num">{h.invalidated_at}</Table.Td>
                    <Table.Td>{h.invalidated_reason}</Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Collapse>
        </>
      )}

      <SignDialog
        opened={open}
        onClose={() => setOpen(false)}
        url={signUrl}
        targetType={card.target_type}
        targets={[{ id: card.target_id, label: card.target_ref }]}
        meaning={card.meaning}
        signerName={card.signer_name}
        firstReauth={firstReauth}
        notes={notes}
      />
    </Card>
  )
}
