// 施設名の欄と、医療機関の辞書（DS-04 21.3）からの候補。2 文字から 0.3 秒待って候補を読み、選ぶと施設名・英語名・医療機関コードを
// 呼ぶ側に渡す（入れた後も欄はそのまま直せる）。辞書がない（url がない）ときはふつうの入力の欄。候補を読めなくても入力は続けられる
import { Combobox, Group, Loader, Stack, Text, TextInput, useCombobox } from "@mantine/core"
import { useEffect, useRef, useState } from "react"
import { useT } from "@/lib/i18n"

export type Institution = {
  code: string
  name_ja: string
  name_en: string | null
  kind: "hospital" | "clinic"
  prefecture: string | null
  postal_code: string | null
  address: string
}

type Props = {
  label: string
  value: string
  onChange: (value: string) => void
  onPick: (item: Institution) => void
  url?: string | null
  description?: string
  required?: boolean
  maxLength?: number
}

export const SEARCH_DELAY_MS = 300

export default function InstitutionNameInput({ label, value, onChange, onPick, url, description, required, maxLength }: Props) {
  const t = useT()
  const combobox = useCombobox({ onDropdownClose: () => combobox.resetSelectedOption() })
  const [items, setItems] = useState<Institution[]>([])
  const [state, setState] = useState<"idle" | "loading" | "done" | "failed">("idle")
  const [query, setQuery] = useState("")
  const picked = useRef(false)

  useEffect(() => {
    if (!url || query.trim().length < 2) {
      setItems([])
      setState("idle")
      return
    }
    const controller = new AbortController()
    const timer = window.setTimeout(() => {
      setState("loading")
      fetch(`${url}?${new URLSearchParams({ q: query }).toString()}`, {
        headers: { Accept: "application/json" },
        credentials: "same-origin",
        signal: controller.signal,
      })
        .then((r) => (r.ok ? r.json() : Promise.reject(new Error(String(r.status)))))
        .then((data: { items: Institution[] }) => {
          setItems(data.items)
          setState("done")
        })
        .catch((e: Error) => {
          if (e.name !== "AbortError") setState("failed")
        })
    }, SEARCH_DELAY_MS)
    return () => {
      window.clearTimeout(timer)
      controller.abort()
    }
  }, [url, query])

  if (!url) {
    return (
      <TextInput
        label={label}
        description={description}
        required={required}
        maxLength={maxLength}
        value={value}
        onChange={(e) => onChange(e.currentTarget.value)}
      />
    )
  }

  const pick = (code: string) => {
    const item = items.find((i) => i.code === code)
    if (!item) return
    picked.current = true
    onPick(item)
    setQuery("")
    combobox.closeDropdown()
  }

  return (
    <Combobox store={combobox} onOptionSubmit={pick} withinPortal>
      <Combobox.Target>
        <TextInput
          label={label}
          description={description}
          required={required}
          maxLength={maxLength}
          placeholder={t("institutions.search.placeholder")}
          value={value}
          autoComplete="off"
          data-testid="institution-name"
          rightSection={state === "loading" ? <Loader size={14} /> : null}
          onChange={(e) => {
            const v = e.currentTarget.value
            picked.current = false
            onChange(v)
            setQuery(v)
            combobox.openDropdown()
            combobox.updateSelectedOptionIndex()
          }}
          onFocus={() => value.trim().length >= 2 && !picked.current && combobox.openDropdown()}
          onBlur={() => combobox.closeDropdown()}
        />
      </Combobox.Target>
      <Combobox.Dropdown hidden={state === "idle"}>
        <Combobox.Options mah={360} style={{ overflowY: "auto" }} data-testid="institution-options">
          {state === "failed" && <Combobox.Empty>{t("institutions.search.failed")}</Combobox.Empty>}
          {state === "done" && items.length === 0 && <Combobox.Empty>{t("institutions.search.no_match")}</Combobox.Empty>}
          {items.map((item) => (
            <Combobox.Option value={item.code} key={item.code}>
              <Stack gap={0}>
                <Group gap="xs" wrap="nowrap" justify="space-between">
                  <Text size="sm" fw={500}>
                    {item.name_ja}
                  </Text>
                  <Text size="xs" c="dimmed" ff="monospace">
                    {item.code}
                  </Text>
                </Group>
                <Text size="xs" c="dimmed">
                  {item.name_en ?? t("institutions.search.no_name_en")}
                </Text>
                <Text size="xs" c="dimmed">
                  {t(`institutions.kinds.${item.kind}`)}
                  {t("common.dot")}
                  {item.prefecture}
                  {item.address}
                </Text>
              </Stack>
            </Combobox.Option>
          ))}
        </Combobox.Options>
      </Combobox.Dropdown>
    </Combobox>
  )
}
