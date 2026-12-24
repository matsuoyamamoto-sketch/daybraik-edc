// 申請の内容と決定（DS-04 7 章）。施設の一括（本番の MCP が作る）は site.manage を持つ人が確かめて反映する（申請した本人も可）。
// ユーザーの一括は user.manage を持つ人（申請した本人も可。2026-12-16）、取り下げは申請者本人。一括の申請は、反映のときに今の状態で plan を計算し直す
import { Link, useForm } from "@inertiajs/react"
import { Anchor, Badge, Button, Card, Code, Group, Stack, Text, Textarea, Title } from "@mantine/core"
import { useState, type FormEvent } from "react"
import InfoTable, { type InfoRow } from "@/components/InfoTable"
import PageHeader from "@/components/PageHeader"
import PublishRequest, { type Publish } from "@/components/release/PublishRequest"
import SitePlanView, { type SitePlan } from "@/components/SitePlanView"
import { useT } from "@/lib/i18n"
import { REQUEST_COLORS } from "./Index"

type Action = { label: string; url: string }
type Props = {
  study: { id: number; oid: string }
  request: {
    label: string
    kind: string
    status: string
    status_code: string
    change_reason: string
    requester: string
    mcp_plan_id: string | null
    request_id: string
    payload_sha256: string
    decider: string | null
    decision_comment: string | null
  }
  plan: SitePlan | null
  publish?: Publish | null
  actions: Partial<Record<"approve" | "reject" | "withdraw", Action>>
  pending: boolean
  urls: { index: string }
}

const ACTION_COLORS = { approve: "teal", reject: "red", withdraw: "gray" } as const

function DecideForm({ actions }: { actions: Props["actions"] }) {
  const t = useT()
  const form = useForm({ comment: "" })
  const [sent, setSent] = useState<string | null>(null)
  const send = (key: keyof typeof ACTION_COLORS, e: FormEvent) => {
    e.preventDefault()
    const action = actions[key]
    if (!action) return
    setSent(key)
    form.post(action.url, { preserveScroll: true, preserveState: true, onFinish: () => setSent(null) })
  }
  return (
    <Stack gap="sm">
      <Title order={3} size="h4">
        {t("change_requests.show.decide")}
      </Title>
      <Textarea
        label={t("change_requests.fields.decision_comment")}
        description={t("change_requests.show.comment_hint")}
        maxLength={1000}
        autosize
        minRows={3}
        value={form.data.comment}
        onChange={(e) => form.setData("comment", e.currentTarget.value)}
      />
      <Group gap="xs">
        {(Object.keys(ACTION_COLORS) as (keyof typeof ACTION_COLORS)[])
          .filter((key) => actions[key])
          .map((key) => (
            <Button
              key={key}
              color={ACTION_COLORS[key]}
              variant={key === "approve" ? "filled" : "light"}
              loading={sent === key}
              disabled={form.processing && sent !== key}
              onClick={(e) => send(key, e)}
            >
              {actions[key]?.label}
            </Button>
          ))}
      </Group>
    </Stack>
  )
}

export default function ChangeRequestsShow({ study, request, plan, publish, actions, pending, urls }: Props) {
  const t = useT()
  const rows: InfoRow[] = [
    { label: t("change_requests.fields.kind"), value: request.kind },
    {
      label: t("change_requests.fields.status"),
      value: (
        <Badge variant="light" color={REQUEST_COLORS[request.status_code] ?? "gray"}>
          {request.status}
        </Badge>
      ),
    },
    { label: t("change_requests.fields.change_reason"), value: request.change_reason },
    { label: t("change_requests.fields.requester"), value: request.requester },
  ]
  if (request.mcp_plan_id) rows.push({ label: t("change_requests.fields.plan"), value: <Code>{request.mcp_plan_id}</Code> })
  rows.push({ label: t("change_requests.fields.request_id"), value: <Code>{request.request_id}</Code> })
  rows.push({ label: "payload_sha256", value: <Code>{request.payload_sha256}</Code> })
  if (request.decider) {
    rows.push({ label: t("change_requests.fields.decider"), value: request.decider })
    rows.push({ label: t("change_requests.fields.decision_comment"), value: request.decision_comment })
  }
  const hasActions = Object.keys(actions).length > 0

  return (
    <Stack gap="lg">
      <PageHeader title={t("change_requests.show.title", { oid: study.oid, ref: request.label })} />
      <Anchor component={Link} href={urls.index} size="sm">
        {t("change_requests.back")}
      </Anchor>
      <Card withBorder padding="lg" maw={960}>
        <InfoTable rows={rows} />
      </Card>
      {plan && (
        <Card withBorder padding="lg">
          <Stack gap="sm">
            <SitePlanView plan={plan} />
            <Text size="sm" c="dimmed">
              {t("change_requests.show.recompute_hint")}
            </Text>
          </Stack>
        </Card>
      )}
      {publish && <PublishRequest publish={publish} />}
      {hasActions ? (
        <Card withBorder padding="lg" maw={960}>
          <DecideForm actions={actions} />
        </Card>
      ) : (
        pending && (
          <Text size="sm" c="dimmed">
            {t("change_requests.show.no_actions")}
          </Text>
        )
      )}
    </Stack>
  )
}
