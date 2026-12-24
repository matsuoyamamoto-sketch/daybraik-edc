// 理由を 1 つ入れて送る操作（取り下げ・使用終了・利用者の操作・接続の失効など）。理由は監査証跡に残る
import { useForm } from "@inertiajs/react"
import { Button, Group, TextInput } from "@mantine/core"
import type { FormEvent } from "react"

type Props = {
  url: string
  label: string
  placeholder: string
  name?: string
  minLength?: number
  maxLength?: number
  extra?: Record<string, string>
  color?: string
}

export default function ReasonForm({ url, label, placeholder, name = "reason", minLength, maxLength = 1000, extra = {}, color }: Props) {
  const form = useForm<Record<string, string>>({ [name]: "", ...extra })
  const submit = (e: FormEvent) => {
    e.preventDefault()
    form.post(url, { preserveScroll: true, onSuccess: () => form.reset() })
  }
  return (
    <form onSubmit={submit}>
      <Group gap="xs" wrap="nowrap" align="flex-end">
        <TextInput
          aria-label={placeholder}
          placeholder={placeholder}
          required
          minLength={minLength}
          maxLength={maxLength}
          value={form.data[name]}
          onChange={(e) => form.setData(name, e.currentTarget.value)}
          style={{ flex: 1 }}
          size="xs"
        />
        <Button type="submit" size="xs" variant="light" color={color} loading={form.processing}>
          {label}
        </Button>
      </Group>
    </form>
  )
}
