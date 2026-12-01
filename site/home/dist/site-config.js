/* 作者只需修改本文件，填写方法见 site/home/README.md。
   所有内容会公开显示，请不要填写密钥或私人信息。图片放在 assets/author/。
   头像和二维码只能用本站的 assets/ 路径：页面的 CSP 只允许加载本站图片，外链图片显示不出来。
   空链接不会跳转；贡献者留空不会生成虚构姓名。保存后刷新网页生效。 */
window.DSH_GO_CONFIG = {
  // 分享元信息：填写后执行 npm run prepare:publish，写入静态 HTML。
  // 不更换品牌时保留标题、描述；siteUrl 填最终完整网址，目录网址以 / 结尾。
  metadata: {
    title: "DSH App · 万物皆插件，随身而行",
    description: "DSH App 是 DSH Go 的派生项目：DSH Go 由 DSH-TUI 作者 ccchimneyyy 打造，是非官方 DeepSeek Harness 移动应用。万物皆插件，现在随身而行。",
    siteUrl: "https://go.dshtui.com/",
    shareImage: "", // 可选：本站 assets/ 图片或完整 HTTPS 图片地址，推荐 1200×630 PNG/JPEG；留空则不生成图片标签
    shareImageAlt: "把 DeepSeek Harness 装进口袋"
  },
  author: {
    avatar: "assets/terminal-mark.svg", // 换成 assets/author/avatar.png 也行；留空则用站点终端字标
    id: "ccch1mneyyy",
    message: "DSH App 是 DSH Go 的派生项目。DSH Go 由 DSH-TUI 作者 ccchimneyyy 精心打造，是非官方 DeepSeek Harness 手机客户端。我们希望把「万物皆插件」的体验带到手机上，让灵感不受地点限制。"
  },
  download: {
    label: "下载 DSH App",
    platform: "Android 8.0+",
    title: "获取 DSH App",
    description: "本派生版尚未配置下载入口。填写下载地址或二维码后，这里会显示对应的下载方式。",
    qrImage: "", // 本站 assets/ 下的二维码；留空则不显示二维码
    qrNote: "扫码获取 DSH App",
    url: "", // 下载入口；留空则不显示下面按钮
    urlLabel: "打开下载页",
    altUrl: "", // 第二个入口：例如 GitHub Releases 最新版本，空值隐藏
    altLabel: "从 GitHub 下载"
  },
  // 仓库导航（repo-line）链接到这里；本派生版指向自己的仓库 Mr-cjf/dsh-app。
  // 首页不调用任何远程计数接口，也不显示 Star 数，只保留这个明确指向本仓库的链接。
  repository: {
    label: "github / Mr-cjf / dsh-app", // 整行文字均可修改
    url: "https://github.com/Mr-cjf/dsh-app"
  },
  // 三行从右向左滚动。每项可指定 row: 1、2 或 3；省略则轮流分配。
  // name 只用于无平台链接的姓名。平台对象的 label 是对应平台显示名。
  // 示例：{ name: "贡献者ID", row: 1 }
  // 示例：{ github: { label: "GitHub ID", url: "https://github.com/用户名" }, row: 2 }
  // 示例：{ bilibili: { label: "B站昵称", url: "https://space.bilibili.com/数字ID" } }
  // 同一项同时写 github、bilibili 即可得到「GitHub ID / B站昵称」。
  contributors: [
    { github: { label: "ccch1mneyyy", url: "https://github.com/ccch1mneyyy" }, row: 1 }
  ]
};
