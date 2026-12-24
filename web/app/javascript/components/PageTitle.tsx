// 画面の題（h2）。ブラウザのタブの題にもする（PageHeader を使わない画面: ログイン前の画面・アカウント・症例・フォーム）
import { Head } from "@inertiajs/react"
import { Title, type TitleProps } from "@mantine/core"

type Props = Omit<TitleProps, "order" | "children"> & { children: string }

export default function PageTitle({ children, ...props }: Props) {
  return (
    <>
      <Head title={children} />
      <Title order={2} {...props}>
        {children}
      </Title>
    </>
  )
}
