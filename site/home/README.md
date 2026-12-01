# DSH App 首页

`https://go.dshtui.com/` 的展示网站，内容为派生项目 **DSH App**（DSH Go 的派生版）。网页由社区开发者 **ClayGao233 / 采云师烧饼**（[GitHub](https://github.com/ClayGao233)、[B站](https://space.bilibili.com/28879571)）制作，作者交付用于 go.dshtui.com；交付包没有附许可证声明，所以这部分不在本仓库的 AGPL-3.0 授权范围内，见 [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md)。页底的「网页开发」署名保留。

纯 HTML、CSS、JavaScript，没有第三方依赖，也不从别的网站加载任何东西。

## 怎么上线

`services/share-worker/scripts/build-site.mjs` 把 `dist/` 拷进 Worker 静态资源 `public/` 的根下，`/` 返回 `index.html`（直接访问 `/index.html` 是 404），页面里的相对路径（`/app.js`、`/assets/…`）按原路径提供，都不经过 Worker；每个文件的安全头写在生成的 `public/_headers` 里。部署照旧：`CF_TOKEN_FILE=… services/share-worker/scripts/provision.sh deploy`。路由、安全头和缓存见 [share-links.md](../../docs/design/share-links.md) §2。

- **CSP**：写在 `dist/index.html` 的 `<meta>` 里，Worker 构建时取出来作为响应头（再加 `frame-ancestors 'none'`）。脚本只能是本站文件，没有内联脚本和事件属性；样式表只能是本站文件，允许内联 `style` 属性（开场动画用 `style="--order:…"` 这类 CSS 变量）；图片只能是本站的；`connect-src` 只有本站，首页不发起任何远程请求。所以头像、二维码要放在 `dist/assets/author/`，不能填外链。
- **仓库链接**：首页只有一条指向本派生版仓库 `https://github.com/Mr-cjf/dsh-app` 的导航链接（`repository.url`）。页面不再调用 `/api/github/stars`，也不显示 Star 数——不再有「数字来自上游仓库、链接指向本仓库」这种错配。Worker 侧的该接口保持原样，本仓库不改它。
- **搜索引擎**：首页和它的文件可以被收录（`robots.txt` 只放行这些，其余页面仍是 `noindex`）。
- **缓存**：HTML `no-cache`，其余文件一小时。换图请换文件名（例如 `download-qr-v3.png`），不要同名覆盖。

## 改内容

1. 所有可填项都在 `dist/site-config.js`：作者头像 / ID / 自述、下载入口（二维码、下载页、GitHub Releases）、平台说明、仓库、贡献者、分享元信息。
2. 改了 `metadata` 后运行 `npm run prepare:publish`，把标题、描述、canonical、Open Graph 写进 `dist/index.html`。
3. 运行 `npm run check`（语法）、`npm run check:content`（必填项、链接、本地图片）、`npm test`（发布工具的回归用例），再在 `services/share-worker` 跑 `npm test`。

以上命令都只用 Node，不联网，不需要 `npm install`。`npm run dev` 在 http://127.0.0.1:4173/ 本地预览（首页不请求任何远程接口）。

下载二维码是可选项：填 `download.qrImage` 指向 `dist/assets/author/` 下的 PNG，内容必须和 `download.url` 一致，纠错级别 M、每格 10 像素、留白 4 格（`qrencode -t PNG -l M -s 10 -m 4` 或同等工具），改地址就重新生成并换文件名再扫码核对。`download.url`、`download.altUrl`、`download.qrImage` 全空时页面不显示下载按钮和二维码，`npm run check:content` 会报「至少提供一种下载方式」——这是发布前的待配置门禁，不是可以放行的状态。默认的 `download.description` 里也写着「尚未配置下载入口」，占位文字连同门禁会一起报出来，共两条 `download` 开头的错误。

下载入口已从本派生版退役，所以按钮的默认状态是关的：`dist/index.html` 里 `[data-dialog="download"]` 按钮带 `hidden`，`dist/author-ui.js` 只在 `download.url` 或 `download.qrImage` 解析出有效地址时才把它显示出来，不会基于旧版本或猜的地址造下载链接。浏览器禁用 JS 时按钮保持隐藏，不会留下点了没反应的控件。平台说明 `#platform-label` 同理，只在有下载入口时一并显示。占位文字（`待填写`、`待公布`、`即将公布`、`请填写`、`尚未配置`、`尚未公布`、`暂未配置`）会被 `check:content` 判为未填完，所以留着「尚未配置下载入口」之类的草稿描述时检查不会通过，这正是退役期应有的拦截。

分享封面 `metadata.shareImage` 同样可选，留空时元信息只生成标题和描述，不生成 `og:image` / `twitter:image`。

## 还要作者确认

当前填的是暂定内容：作者 ID `ccch1mneyyy`、头像用本站终端字标、分享封面留空（本派生版未提供社交预览图）。下载入口已按退役处理，默认不显示，`download.url` / `download.altUrl` / `download.qrImage` 保持空值。

去旧品牌的范围只到本派生版自己的身份表述：首页标题、文案与分享元信息用 **DSH App**，仓库导航（代码框与 Star 气泡）指向本仓库 `https://github.com/Mr-cjf/dsh-app`，不再显示 Star 数。页底「由 DSH-TUI 作者 ccchimneyyy 精心打造」、友情链接里的 DSH-TUI / dsh-TUI 开源仓库、以及「关于作者」弹窗，都是对上游原作者与 DSH Go 的署名和致谢，按原样保留，不代表本仓库或本派生版以原作者身份发布，请勿把它们改成新仓地址。

本页只声明派生关系（「DSH App 是 DSH Go 的派生项目」），不主张拥有 `go.dshtui.com` 这个域名或其上游品牌；部署域名、canonical 仍按 `metadata.siteUrl` 填写，本轮不改。

确认或替换后按上面的步骤重新检查。
