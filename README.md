# 速剪坊（Mac 版 + Windows 版源码）

审片 + 剪辑工具。一个仓库里放两个版本，在 GitHub 上一次打包出来。

## 目录

| 位置 | 内容 |
|---|---|
| `mac/` | Mac 版（Swift，只用苹果自带的框架） |
| `windows/` | Windows 版（Electron） |
| `.github/workflows/build.yml` | GitHub 自动打包（Mac、Windows 同时打） |

## 在 GitHub 上打包

1. 新建一个仓库（建议设成**私有**），把这个文件夹里的所有东西传上去。
   注意 `.github` 是隐藏文件夹，Mac 的访达默认看不到，拖拽上传时容易漏掉。
   漏了的话，在仓库页面点 **Add file → Create new file**，文件名填
   `.github/workflows/build.yml`，把本文件夹里同名文件的内容粘贴进去，提交。
2. 仓库页面 → **Actions** → **打包 Mac 和 Windows 版** → **Run workflow**。
3. 两个版本同时打，大约 10 分钟。跑完点进这次运行，页面底部 **Artifacts** 里有两个：
   - `速剪坊-mac`：解压得到 `速剪坊-mac.zip`，再解压就是 `速剪坊.app`
   - `速剪坊-windows`：解压得到安装程序 `.exe`

想发正式版本：推送一个 `v` 开头的标签（比如 `v1.2`），两个版本会一起发布到 **Releases**。

## 第一次打开

- Mac：软件用的是临时签名，第一次打开可能被拦。在访达里右键 `速剪坊.app` → 打开，
  或到「系统设置 → 隐私与安全性」里点「仍要打开」。
- Windows：没有签名，安装时可能弹出「Windows 已保护你的电脑」，点「更多信息」→「仍要运行」。

## 在自己电脑上打包

- Mac（需要 Xcode 或命令行工具）：`cd mac && ./build.sh`
- Windows（需要 Node.js）：`cd windows && npm ci && npm run dist`

源码里没有任何密钥。Gladia 密钥在软件里填。

软件原名「动画快审」。改名后，存数据的文件夹仍沿用旧名（Mac：`~/Library/Application Support/动画快审`），以前的设置、密钥、字幕缓存都能继续用。
