# 使っている部品とライセンス

`bin/rails edc:licenses`（`web/lib/tasks/edc_licenses.rake`）が Gemfile.lock と package-lock.json から作る。手で直さない。

- 「実行」は動いているソフトに入るもの、「開発・テスト」「道具」は別のプログラムとして動かすだけのもの（実行 152 件、道具 6 件、開発・テスト 176 件）。
- 「A / B」「A OR B」は、どちらかを選べる。
- `brakeman` は自由なソフトのライセンスではないが、CI の検査に使うだけで、組み込みも配布もしない。

## リポジトリに入れて配るもの

| 名前 | 版 | ライセンス | 使いみち |
|---|---|---|---|
| Noto Sans JP（フォント） |  | OFL-1.1 | PDF に埋め込む。ライセンスの文は `web/vendor/fonts/noto-sans-jp/OFL.txt` |
| SecLists のよく使われるパスワードの一覧 | コミット 7a5ba43 | MIT | `web/config/identity/common_passwords_ncsc_100k.txt`。Copyright (c) 2018 Daniel Miessler（下の MIT の文） |

MIT License（SecLists。Copyright (c) 2018 Daniel Miessler）:

```text
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## gem

| 名前 | 版 | ライセンス | 使いみち |
|---|---|---|---|
| action_text-trix | 2.1.21 | MIT | 実行 |
| actioncable | 8.1.4.1 | MIT | 実行 |
| actionmailbox | 8.1.4.1 | MIT | 実行 |
| actionmailer | 8.1.4.1 | MIT | 実行 |
| actionpack | 8.1.4.1 | MIT | 実行 |
| actiontext | 8.1.4.1 | MIT | 実行 |
| actionview | 8.1.4.1 | MIT | 実行 |
| activejob | 8.1.4.1 | MIT | 実行 |
| activemodel | 8.1.4.1 | MIT | 実行 |
| activerecord | 8.1.4.1 | MIT | 実行 |
| activestorage | 8.1.4.1 | MIT | 実行 |
| activesupport | 8.1.4.1 | MIT | 実行 |
| addressable | 2.10.0 | Apache-2.0 | 実行 |
| ast | 2.4.3 | MIT | 開発・テスト |
| aws-eventstream | 1.4.1 | Apache-2.0 | 実行 |
| aws-partitions | 1.1326.0 | Apache-2.0 | 実行 |
| aws-sdk-core | 3.278.0 | Apache-2.0 | 実行 |
| aws-sdk-kms | 1.149.0 | Apache-2.0 | 実行 |
| aws-sdk-s3 | 1.250.0 | Apache-2.0 | 実行 |
| aws-sigv4 | 1.12.1 | Apache-2.0 | 実行 |
| base64 | 0.3.0 | Ruby / BSD-2-Clause | 実行 |
| bcrypt | 3.1.22 | MIT | 実行 |
| bigdecimal | 4.1.3 | Ruby / BSD-2-Clause | 実行 |
| bindex | 0.8.1 | MIT | 開発・テスト |
| bootsnap | 1.27.1 | MIT | 実行 |
| brakeman | 8.1.1 | Brakeman Public Use License | 開発・テスト |
| builder | 3.3.0 | MIT | 実行 |
| bundler-audit | 0.9.3 | GPL-3.0-or-later | 開発・テスト |
| caxlsx | 4.5.0 | MIT | 実行 |
| chunky_png | 1.4.0 | MIT | 実行 |
| concurrent-ruby | 1.3.8 | MIT | 実行 |
| connection_pool | 3.0.3 | MIT | 実行 |
| crass | 1.0.10 | MIT | 実行 |
| csv | 3.3.7 | Ruby / BSD-2-Clause | 実行 |
| date | 3.6.0 | Ruby / BSD-2-Clause | 実行 |
| debug | 1.11.1 | Ruby / BSD-2-Clause | 開発・テスト |
| diff-lcs | 1.6.2 | MIT / Artistic-1.0-Perl / GPL-2.0-or-later | 開発・テスト |
| doorkeeper | 5.9.10 | MIT | 実行 |
| drb | 2.2.3 | Ruby / BSD-2-Clause | 実行 |
| erb | 6.0.7 | Ruby / BSD-2-Clause | 実行 |
| erubi | 1.13.1 | MIT | 実行 |
| et-orbi | 1.4.2 | MIT | 実行 |
| ferrum | 0.22.0 | MIT | 実行 |
| fugit | 1.14.0 | MIT | 実行 |
| globalid | 1.5.0 | MIT | 実行 |
| hana | 1.3.7 | MIT | 実行 |
| htmlentities | 4.4.2 | MIT | 実行 |
| i18n | 1.15.2 | MIT | 実行 |
| inertia_rails | 3.24.0 | MIT | 実行 |
| io-console | 0.9.5 | Ruby / BSD-2-Clause | 実行 |
| irb | 1.19.0 | Ruby / BSD-2-Clause | 実行 |
| jmespath | 1.7.0 | Apache-2.0 | 実行 |
| jsbundling-rails | 1.3.1 | MIT | 実行 |
| json | 3.2.0 | Ruby | 実行 |
| json_schemer | 2.5.0 | MIT | 実行 |
| language_server-protocol | 3.17.0.6 | MIT | 開発・テスト |
| lint_roller | 1.1.0 | MIT | 開発・テスト |
| logger | 1.7.0 | Ruby / BSD-2-Clause | 実行 |
| loofah | 2.25.3 | MIT | 実行 |
| mail | 2.9.1 | MIT | 実行 |
| marcel | 1.2.1 | MIT / Apache-2.0 | 実行 |
| mcp | 1.12.0 | Apache-2.0 | 実行 |
| mini_mime | 1.1.5 | MIT | 実行 |
| minitest | 6.1.0 | MIT | 実行 |
| msgpack | 1.8.7 | Apache-2.0 | 実行 |
| net-imap | 0.6.8 | Ruby / BSD-2-Clause | 実行 |
| net-pop | 0.1.2 | Ruby / BSD-2-Clause | 実行 |
| net-protocol | 0.4.0 | Ruby / BSD-2-Clause | 実行 |
| net-smtp | 0.5.2 | Ruby / BSD-2-Clause | 実行 |
| nio4r | 2.7.5 | MIT / BSD-2-Clause | 実行 |
| nokogiri | 1.19.7 | MIT | 実行 |
| parallel | 2.3.0 | MIT | 開発・テスト |
| parser | 3.3.14.0 | MIT | 開発・テスト |
| pg | 1.7.0 | BSD-2-Clause | 実行 |
| pp | 0.6.4 | Ruby / BSD-2-Clause | 実行 |
| prettyprint | 0.2.1 | Ruby / BSD-2-Clause | 実行 |
| prism | 2.1.0 | MIT | 実行 |
| propshaft | 1.3.2 | MIT | 実行 |
| public_suffix | 7.1.0 | MIT | 実行 |
| puma | 8.1.4 | BSD-3-Clause | 実行 |
| raabro | 1.5.0 | MIT | 実行 |
| racc | 1.8.1 | Ruby / BSD-2-Clause | 実行 |
| rack | 3.2.9 | MIT | 実行 |
| rack-session | 2.1.2 | MIT | 実行 |
| rack-test | 2.3.0 | MIT | 実行 |
| rackup | 2.3.1 | MIT | 実行 |
| rails | 8.1.4.1 | MIT | 実行 |
| rails-dom-testing | 2.3.0 | MIT | 実行 |
| rails-html-sanitizer | 1.7.2 | MIT | 実行 |
| railties | 8.1.4.1 | MIT | 実行 |
| rainbow | 3.1.1 | MIT | 開発・テスト |
| rake | 13.4.2 | MIT | 実行 |
| rbs | 4.2.0 | BSD-2-Clause / Ruby | 実行 |
| rdoc | 8.2.0 | Ruby / GPL-2.0-only | 実行 |
| regexp_parser | 2.13.4 | MIT | 実行 |
| reline | 0.7.0 | Ruby | 実行 |
| rexml | 3.5.2 | BSD-2-Clause | 実行 |
| roo | 4.0.0 | MIT | 実行 |
| rotp | 6.4.0 | MIT | 実行 |
| rqrcode | 3.2.0 | MIT | 実行 |
| rqrcode_core | 2.1.0 | MIT | 実行 |
| rspec-core | 3.13.7 | MIT | 開発・テスト |
| rspec-expectations | 3.13.6 | MIT | 開発・テスト |
| rspec-mocks | 3.13.9 | MIT | 開発・テスト |
| rspec-rails | 8.1.0 | MIT | 開発・テスト |
| rspec-support | 3.13.8 | MIT | 開発・テスト |
| rubocop | 1.93.0 | MIT | 開発・テスト |
| rubocop-ast | 1.54.0 | MIT | 開発・テスト |
| rubocop-performance | 1.27.0 | MIT | 開発・テスト |
| rubocop-rails | 2.38.0 | MIT | 開発・テスト |
| rubocop-rails-omakase | 1.1.0 | MIT | 開発・テスト |
| ruby-progressbar | 1.13.0 | MIT | 開発・テスト |
| rubyzip | 3.9.0 | BSD-2-Clause | 実行 |
| securerandom | 0.4.1 | Ruby / BSD-2-Clause | 実行 |
| simpleidn | 0.3.0 | MIT | 実行 |
| solid_queue | 1.7.2 | MIT | 実行 |
| thor | 1.5.0 | MIT | 実行 |
| timeout | 0.6.1 | Ruby / BSD-2-Clause | 実行 |
| tsort | 0.2.0 | Ruby / BSD-2-Clause | 実行 |
| tzinfo | 2.0.6 | MIT | 実行 |
| ulid | 1.4.0 | MIT | 実行 |
| unicode-display_width | 3.3.0 | MIT | 開発・テスト |
| unicode-emoji | 4.3.0 | MIT | 開発・テスト |
| uri | 1.1.2 | Ruby / BSD-2-Clause | 実行 |
| useragent | 0.16.11 | MIT | 実行 |
| web-console | 4.3.0 | MIT | 開発・テスト |
| websocket-driver | 0.9.2 | Apache-2.0 | 実行 |
| websocket-extensions | 0.3.0 | Apache-2.0 | 実行 |
| zeitwerk | 2.8.3 | MIT | 実行 |

## npm

| 名前 | 版 | ライセンス | 使いみち |
|---|---|---|---|
| @babel/code-frame | 7.29.17 | MIT | 開発・テスト |
| @babel/helper-validator-identifier | 7.29.17 | MIT | 開発・テスト |
| @babel/runtime | 7.29.17 | MIT | 実行 |
| @esbuild/aix-ppc64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/android-arm | 0.28.2 | MIT | 開発・テスト |
| @esbuild/android-arm64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/android-x64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/darwin-arm64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/darwin-x64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/freebsd-arm64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/freebsd-x64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/linux-arm | 0.28.2 | MIT | 開発・テスト |
| @esbuild/linux-arm64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/linux-ia32 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/linux-loong64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/linux-mips64el | 0.28.2 | MIT | 開発・テスト |
| @esbuild/linux-ppc64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/linux-riscv64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/linux-s390x | 0.28.2 | MIT | 開発・テスト |
| @esbuild/linux-x64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/netbsd-arm64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/netbsd-x64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/openbsd-arm64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/openbsd-x64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/openharmony-arm64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/sunos-x64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/win32-arm64 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/win32-ia32 | 0.28.2 | MIT | 開発・テスト |
| @esbuild/win32-x64 | 0.28.2 | MIT | 開発・テスト |
| @exodus/bytes | 1.16.0 | MIT | 開発・テスト |
| @floating-ui/core | 1.8.0 | MIT | 実行 |
| @floating-ui/dom | 1.8.0 | MIT | 実行 |
| @floating-ui/react | 0.27.20 | MIT | 実行 |
| @floating-ui/react-dom | 2.1.9 | MIT | 実行 |
| @floating-ui/utils | 0.2.12 | MIT | 実行 |
| @inertiajs/core | 3.11.0 | MIT | 実行 |
| @inertiajs/react | 3.11.0 | MIT | 実行 |
| @jridgewell/resolve-uri | 3.1.3 | MIT | 実行 |
| @jridgewell/sourcemap-codec | 1.6.0 | MIT | 実行 |
| @jridgewell/trace-mapping | 0.3.31 | MIT | 実行 |
| @mantine/core | 9.9.0 | MIT | 実行 |
| @mantine/dates | 9.9.0 | MIT | 実行 |
| @mantine/hooks | 9.9.0 | MIT | 実行 |
| @mantine/modals | 9.9.0 | MIT | 実行 |
| @mantine/notifications | 9.9.0 | MIT | 実行 |
| @mantine/store | 9.9.0 | MIT | 実行 |
| @oxc-project/types | 0.160.0 | MIT | 開発・テスト |
| @playwright/test | 1.65.2 | Apache-2.0 | 開発・テスト |
| @rolldown/binding-android-arm-eabi | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-android-arm64 | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-darwin-arm64 | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-darwin-x64 | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-freebsd-x64 | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-linux-arm-gnueabihf | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-linux-arm64-gnu | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-linux-arm64-musl | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-linux-ppc64-gnu | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-linux-s390x-gnu | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-linux-x64-gnu | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-linux-x64-musl | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-openharmony-arm64 | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-wasm32-wasi | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-win32-arm64-msvc | 1.3.4 | MIT | 開発・テスト |
| @rolldown/binding-win32-x64-msvc | 1.3.4 | MIT | 開発・テスト |
| @rolldown/pluginutils | 1.1.1 | MIT | 開発・テスト |
| @tabler/icons | 3.55.0 | MIT | 実行 |
| @tabler/icons-react | 3.55.0 | MIT | 実行 |
| @testing-library/dom | 10.4.2 | MIT | 開発・テスト |
| @testing-library/react | 16.3.3 | MIT | 開発・テスト |
| @types/aria-query | 5.0.4 | MIT | 開発・テスト |
| @types/chai | 5.2.3 | MIT | 開発・テスト |
| @types/deep-eql | 4.0.2 | MIT | 開発・テスト |
| @types/estree | 1.0.11 | MIT | 開発・テスト |
| @types/react | 19.3.3 | MIT | 実行 |
| @types/react-dom | 19.3.0 | MIT | 実行 |
| @typescript/typescript-aix-ppc64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-darwin-arm64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-darwin-x64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-freebsd-arm64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-freebsd-x64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-linux-arm | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-linux-arm64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-linux-loong64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-linux-mips64el | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-linux-ppc64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-linux-riscv64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-linux-s390x | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-linux-x64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-netbsd-arm64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-netbsd-x64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-openbsd-arm64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-openbsd-x64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-sunos-x64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-win32-arm64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @typescript/typescript-win32-x64 | 7.0.2 | Apache-2.0 | 開発・テスト |
| @vitest/mocker | 5.1.2 | MIT | 開発・テスト |
| @vitest/spy | 5.1.2 | MIT | 開発・テスト |
| ansi-regex | 5.0.1 | MIT | 開発・テスト |
| ansi-styles | 5.2.0 | MIT | 開発・テスト |
| aria-query | 5.3.0 | Apache-2.0 | 開発・テスト |
| assertion-error | 2.0.1 | MIT | 開発・テスト |
| bcp-47 | 2.1.2 | MIT | 開発・テスト |
| bcp-47-match | 2.0.3 | MIT | 開発・テスト |
| chai | 6.3.0 | MIT | 開発・テスト |
| clsx | 2.1.1 | MIT | 実行 |
| csstype | 3.2.4 | MIT | 実行 |
| data-urls | 8.0.0 | MIT | 開発・テスト |
| dayjs | 1.11.23 | MIT | 実行 |
| decimal.js | 10.6.0 | MIT | 開発・テスト |
| dequal | 2.0.3 | MIT | 開発・テスト |
| detect-libc | 2.1.2 | Apache-2.0 | 開発・テスト |
| detect-node-es | 1.1.0 | MIT | 実行 |
| dom-accessibility-api | 0.5.16 | MIT | 開発・テスト |
| dom-helpers | 5.2.1 | MIT | 実行 |
| entities | 9.0.0 | BSD-2-Clause | 開発・テスト |
| es-module-lexer | 2.3.2 | MIT | 開発・テスト |
| es-toolkit | 1.53.2 | MIT | 実行 |
| esbuild | 0.28.2 | MIT | 開発・テスト |
| estree-walker | 3.0.3 | MIT | 開発・テスト |
| expect-type | 1.4.0 | Apache-2.0 | 開発・テスト |
| fdir | 6.5.0 | MIT | 開発・テスト |
| fsevents | 2.3.3 | MIT | 開発・テスト |
| get-nonce | 1.0.1 | MIT | 実行 |
| html-encoding-sniffer | 7.0.0 | MIT | 開発・テスト |
| is-alphabetical | 2.0.1 | MIT | 開発・テスト |
| is-alphanumerical | 2.0.1 | MIT | 開発・テスト |
| is-decimal | 2.0.1 | MIT | 開発・テスト |
| is-potential-custom-element-name | 1.0.1 | MIT | 開発・テスト |
| js-tokens | 4.0.0 | MIT | 実行 |
| jsdom | 31.0.1 | MIT | 開発・テスト |
| laravel-precognition | 2.1.1 | MIT | 実行 |
| lightningcss | 1.33.0 | MPL-2.0 | 開発・テスト |
| lightningcss-android-arm64 | 1.33.0 | MPL-2.0 | 開発・テスト |
| lightningcss-darwin-arm64 | 1.33.0 | MPL-2.0 | 開発・テスト |
| lightningcss-darwin-x64 | 1.33.0 | MPL-2.0 | 開発・テスト |
| lightningcss-freebsd-x64 | 1.33.0 | MPL-2.0 | 開発・テスト |
| lightningcss-linux-arm-gnueabihf | 1.33.0 | MPL-2.0 | 開発・テスト |
| lightningcss-linux-arm64-gnu | 1.33.0 | MPL-2.0 | 開発・テスト |
| lightningcss-linux-arm64-musl | 1.33.0 | MPL-2.0 | 開発・テスト |
| lightningcss-linux-x64-gnu | 1.33.0 | MPL-2.0 | 開発・テスト |
| lightningcss-linux-x64-musl | 1.33.0 | MPL-2.0 | 開発・テスト |
| lightningcss-win32-arm64-msvc | 1.33.0 | MPL-2.0 | 開発・テスト |
| lightningcss-win32-x64-msvc | 1.33.0 | MPL-2.0 | 開発・テスト |
| loose-envify | 1.4.0 | MIT | 実行 |
| lru-cache | 11.5.4 | BlueOak-1.0.0 | 開発・テスト |
| lz-string | 1.5.0 | MIT | 開発・テスト |
| magic-string | 1.4.5 | MIT | 開発・テスト |
| nanoid | 3.3.20 | MIT | 開発・テスト |
| napi-windows-process-start-time | 0.1.0 | MIT | 開発・テスト |
| object-assign | 4.1.1 | MIT | 実行 |
| obug | 3.0.0 | MIT | 開発・テスト |
| parse5 | 8.1.1 | MIT | 開発・テスト |
| parse5-parser-stream | 8.1.1 | MIT | 開発・テスト |
| picocolors | 1.1.1 | ISC | 開発・テスト |
| picomatch | 4.0.7 | MIT | 開発・テスト |
| playwright | 1.65.2 | Apache-2.0 | 開発・テスト |
| playwright-core | 1.65.2 | Apache-2.0 | 開発・テスト |
| postcss | 8.5.34 | MIT | 開発・テスト |
| pretty-format | 27.5.1 | MIT | 開発・テスト |
| prop-types | 15.8.1 | MIT | 実行 |
| punycode | 2.3.1 | MIT | 開発・テスト |
| react | 19.3.1 | MIT | 実行 |
| react-dom | 19.3.1 | MIT | 実行 |
| react-is | 16.13.1 | MIT | 実行 |
| react-is | 17.0.2 | MIT | 開発・テスト |
| react-number-format | 5.4.5 | MIT | 実行 |
| react-remove-scroll | 2.7.2 | MIT | 実行 |
| react-remove-scroll-bar | 2.3.8 | MIT | 実行 |
| react-style-singleton | 2.2.3 | MIT | 実行 |
| react-transition-group | 4.4.5 | BSD-3-Clause | 実行 |
| rolldown | 1.3.4 | MIT | 開発・テスト |
| saxes | 6.0.0 | ISC | 開発・テスト |
| scheduler | 0.28.0 | MIT | 実行 |
| source-map-js | 1.3.0 | BSD-3-Clause | 開発・テスト |
| std-env | 4.3.0 | MIT | 開発・テスト |
| tabbable | 6.5.3 | MIT | 実行 |
| tagged-tag | 1.0.0 | MIT | 実行 |
| tinybench | 6.2.5 | MIT | 開発・テスト |
| tinyexec | 1.5.1 | MIT | 開発・テスト |
| tinyglobby | 0.2.17 | MIT | 開発・テスト |
| tldts | 7.6.6 | MIT | 開発・テスト |
| tldts-core | 7.6.6 | MIT | 開発・テスト |
| tough-cookie | 6.1.0 | BSD-3-Clause | 開発・テスト |
| tr46 | 7.0.0 | MIT | 開発・テスト |
| tslib | 2.9.1 | 0BSD | 実行 |
| type-fest | 5.10.0 | (MIT OR CC0-1.0) | 実行 |
| typescript | 7.0.2 | Apache-2.0 | 開発・テスト |
| undici | 8.14.1 | MIT | 開発・テスト |
| use-callback-ref | 1.3.3 | MIT | 実行 |
| use-sidecar | 1.1.3 | MIT | 実行 |
| vite | 8.4.1 | MIT | 開発・テスト |
| vitest | 5.1.2 | MIT | 開発・テスト |
| w3c-xmlserializer | 6.0.0 | MIT | 開発・テスト |
| webidl-conversions | 8.0.1 | BSD-2-Clause | 開発・テスト |
| whatwg-mimetype | 5.0.0 | MIT | 開発・テスト |
| whatwg-url | 17.3.0 | MIT | 開発・テスト |
| why-is-node-running | 3.2.1 | MIT | 開発・テスト |
| xml-name-validator | 5.0.0 | Apache-2.0 | 開発・テスト |
| xmlchars | 2.2.0 | MIT | 開発・テスト |

## Python

| 名前 | 版 | ライセンス | 使いみち |
|---|---|---|---|
| jsonschema |  | MIT | 道具 |
| PyYAML |  | MIT | 道具 |
| openpyxl |  | MIT | 道具 |
| python-docx |  | MIT | 道具 |
| PyMuPDF |  | AGPL-3.0-or-later | 道具 |

## R

| 名前 | 版 | ライセンス | 使いみち |
|---|---|---|---|
| jsonlite |  | MIT | 道具 |
