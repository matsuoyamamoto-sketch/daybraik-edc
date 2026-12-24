// 試験のロールの表: 横にロールのコード、縦に権限の短い説明（区分ごと）、持つ権限に○（ユーザーの決定 2026-12-08）。
// ロールの名前・区分はコードに、権限のコードは説明にマウスを乗せると出す（読み上げにはロールの名前も渡す）
import { Table, Text, Tooltip, VisuallyHidden } from "@mantine/core"
import { useT } from "@/lib/i18n"

export type MatrixRole = { code: string; name: string; flags: string[]; permissions: string[]; active: boolean }
export type PermissionGroup = { key: string; label: string; permissions: { code: string; label: string }[] }

const LABEL_WIDTH = 260
const ROLE_WIDTH = 72
const HOVER = { hover: true, focus: false, touch: true }

export default function RoleMatrix({ roles, groups }: { roles: MatrixRole[]; groups: PermissionGroup[] }) {
  const t = useT()
  const held = new Map(roles.map((r) => [r.code, new Set(r.permissions)]))
  const dim = (r: MatrixRole) => (r.active ? undefined : 0.45)
  return (
    <Table.ScrollContainer minWidth={LABEL_WIDTH + ROLE_WIDTH * roles.length} maxHeight="70vh">
      <Table stickyHeader withColumnBorders highlightOnHover verticalSpacing={4} data-testid="role-matrix">
        <Table.Thead>
          <Table.Tr>
            <Table.Th w={LABEL_WIDTH}>{t("studies.show.role_permissions")}</Table.Th>
            {roles.map((r) => (
              <Table.Th key={r.code} w={ROLE_WIDTH} ta="center" opacity={dim(r)}>
                <Tooltip
                  label={[r.name, ...r.flags].join(t("common.dot"))}
                  events={HOVER}
                  withArrow
                >
                  <Text span fw={700} size="sm" style={{ cursor: "help", whiteSpace: "nowrap" }}>
                    {r.code}
                    <VisuallyHidden>{[r.name, ...r.flags].join(t("common.dot"))}</VisuallyHidden>
                  </Text>
                </Tooltip>
              </Table.Th>
            ))}
          </Table.Tr>
        </Table.Thead>
        <Table.Tbody>
          {groups.map((g) => [
            <Table.Tr key={`group-${g.key}`} bg="var(--mantine-color-gray-0)">
              <Table.Td colSpan={roles.length + 1}>
                <Text size="xs" fw={700} c="dimmed">
                  {g.label}
                </Text>
              </Table.Td>
            </Table.Tr>,
            ...g.permissions.map((p) => {
              const anyone = roles.some((r) => held.get(r.code)?.has(p.code))
              return (
                <Table.Tr key={p.code} data-permission={p.code}>
                  <Table.Td>
                    <Tooltip label={p.code} events={HOVER} withArrow position="right">
                      <Text span size="sm" c={anyone ? undefined : "dimmed"} style={{ cursor: "help" }}>
                        {p.label}
                      </Text>
                    </Tooltip>
                  </Table.Td>
                  {roles.map((r) => (
                    <Table.Td key={r.code} ta="center" opacity={dim(r)} data-role={r.code}>
                      {held.get(r.code)?.has(p.code) && (
                        <>
                          <Text span fw={700} c="blue.7" aria-hidden>
                            ○
                          </Text>
                          <VisuallyHidden>{t("studies.show.role_has")}</VisuallyHidden>
                        </>
                      )}
                    </Table.Td>
                  ))}
                </Table.Tr>
              )
            }),
          ])}
        </Table.Tbody>
      </Table>
    </Table.ScrollContainer>
  )
}
