<p align="center">
  <img src="docs/icon.png" width="128" alt="Fader 图标">
</p>

<h1 align="center">Fader</h1>

<p align="center">在菜单栏里给 Mac 上的每个应用单独调音量。</p>

<p align="center">
  <a href="https://github.com/Pama-Lee/Fader/releases/latest/download/Fader.dmg"><img src="docs/download-zh.svg" height="48" alt="下载安装包"></a>
</p>

<p align="center"><a href="README.md">English</a> · <b>简体中文</b></p>

它解决的问题：开着视频通话，对方声音太大，音乐又太小。调大系统音量听清音乐，通话就更吵了。
有了 Fader，把通话拉到 40%，再把系统音量调大，两边都合适。

<p align="center"><img src="docs/panel-zh-Hans.png" width="360" alt="Fader 面板"></p>

- 每个正在出声的应用一行：音量滑块和静音按钮
- 按应用记住设置，下次这个应用出声时自动套用
- 跟随默认输出设备（插上耳机照样生效）
- 不装驱动、不装内核扩展：用的是 Core Audio process tap（macOS 14.2+）
- 100% 的应用不经过 Fader，只有被你调低的应用才会被处理
- 通话时音乐不再被压低：FaceTime、微信通话期间，系统会把其他应用统一压低约 15 dB，Fader 会让它们保持你设定的音量
- 第一次打开有引导，可以设成登录时自动打开
- 界面支持 English、简体中文、繁體中文、日本語

## 环境要求

macOS 14.2 或更新，Apple 芯片和 Intel 的 Mac 都支持（通用应用）。

## 安装

1. 点上面的「下载安装包」，会得到一个 `Fader.dmg`。
2. 双击打开，把 **Fader** 拖到旁边的「应用程序」文件夹上。（没拖、直接在磁盘映像里打开了也行，Fader 会问你要不要帮你移过去。）
3. 在「应用程序」（或启动台）里打开 Fader。屏幕右上角菜单栏会出现一个推子图标，点它就能调音量。Fader 没有 Dock 图标。

第一次打开会有一个简短的引导：图标在哪、授权读取声音、要不要登录时自动打开。之后想改，点面板右下角的齿轮，
里面可以开关「登录时打开」，也能再看一遍引导。

<p align="center"><img src="docs/guide-zh-Hans.png" width="420" alt="Fader 欢迎引导"></p>

安装包用 Developer ID 签名，并经过 Apple 公证，打开时不会有「无法验证开发者」之类的提示。

**找不到图标？** 带刘海的 MacBook 上，菜单栏图标太多时会被刘海挡住。再打开一次 Fader（在「应用程序」、启动台或聚焦搜索里），
音量面板会直接以窗口的形式弹出来。

**更新**：下载新的 `Fader.dmg`，替换「应用程序」里的旧版；或者直接打开新版，点「移到应用程序」。
还在运行的旧版会自己退出，同一时间只会有一个 Fader 在运行。

### 从源码编译

需要 Xcode 26 / Swift 6.2 命令行工具。

```bash
git clone https://github.com/Pama-Lee/Fader.git
cd Fader
scripts/build-app.sh --install   # 编译、签名、拷到 /Applications 并启动
```

不加 `--install` 只会生成 `dist/Fader.app`。应用会分别为 Apple 芯片和 Intel 编译，再用 `lipo` 合成通用版。

脚本会优先用你钥匙串里的 "Apple Development" 证书签名，没有就用 ad hoc 签名。
ad hoc 签名的话，每次重新编译后系统可能会再问一次权限。
`NOTARY_PROFILE=<profile> scripts/release.sh` 会生成签名并公证过的磁盘映像。

### 权限

引导里会请你授权；跳过的话，第一次把某个应用调低时系统会再问。Fader 要靠「录制系统音频」这个权限读取应用的声音、
再用更低的音量放出来。声音只在你的 Mac 上处理，不会录下或发送出去。

如果点了拒绝：系统设置 → 隐私与安全性 → 录屏与系统录音 → 打开 Fader，再在 Fader 面板里点「我已打开」。

## 原理

对每个被调低的应用，Fader 会：

1. 给这个应用的所有音频进程建一个 process tap（浏览器渲染进程、WebKit GPU 进程这类 helper 会归到启动它们的应用名下），
   模式是 `mutedWhenTapped`，Fader 读取期间应用自己的输出被静音；
2. 建一个私有聚合设备，把 tap 和当前默认输出设备组合起来；
3. 在设备的 IO 回调里把 tap 的声音乘上增益写到输出。增益是滑块值的平方，所以 50% ≈ −12 dB。

只有应用在出声时才会建 tap（停下后再保留 8 秒，免得切歌时反复重建）。私有 tap 和聚合设备属于 Fader
自己的进程：Fader 退出、被杀或崩溃时，系统会把它们一起删掉，所有应用都恢复正常音量。

**通话**：使用语音处理的应用（FaceTime、微信和大多数通话软件）会让系统把输出设备上的其他声音压到约 18%（−15 dB）。
Fader 自己放出来的声音本来也会被压低，所以 Fader 把自己登记为一个“压低者”，压低幅度小到听不出（−0.0009 dB），
这样系统就不会再压它。只要有应用同时在放声和录音，Fader 还会把其他正在出声的应用（包括 100% 的）也接过来，
让它们在整个通话期间保持原音量。

设置按 bundle ID 保存：`defaults read dev.fader.app appSettings.v1`。

## 已知限制

- 应用**刚开始**出声时，最开始约 0.1 秒是原音量，之后才被压下来。
- 切换输出设备时，tap 换到新设备会有一下短暂的切换声。
- 多声道输出设备只用前两个声道。
- Intel 版本目前只在 Rosetta 下测过，还没在 Intel Mac 上实测。
- 还没在自带麦克风的输出设备上测过（AirPods、USB 耳机）。Fader 会在自己的 IO 回调里关掉设备的输入流，
  按理不会打开麦克风。
- 默认输出是聚合设备或多输出设备时不支持。

## 诊断

用 `open -n dist/Fader.app --args …` 运行，这样权限检查针对的是 Fader 而不是你的终端：

| 参数 | 作用 |
| --- | --- |
| `--list` | 列出所有有 Core Audio 进程的应用和进程分组（不建 tap；直接运行可执行文件也可以） |
| `--selftest --pid N --out f.json` | 只 tap 进程 N，增益依次取 1 / 0.5 / 0.25 / 0 / 1，记录输入输出 RMS |
| `--hold --pid N --gain G --out f.json` | 一直以增益 G tap 进程 N，直到被杀（测崩溃恢复） |
| `--snapshot f.png [--demo]` | 把面板渲染成图片（真实应用，或固定的演示数据） |
| `--guide dir` | 把欢迎引导的每一页渲染到 `dir`，再用一个不可见的引导窗口实际点一遍（登录项和移动用替身），结果写到 `dir/result.json` |
| `--install-into dir [--relaunch]` | 按「移到应用程序」的方式把应用拷进 `dir`，可选再打开拷过去的那一份 |
| `--login-item [on\|off]` | 查看或修改「登录时打开」 |

启动时多带一个参数 `-onboardingVersion 0`，这次启动就会显示欢迎引导。

查看进程什么时候被静音、什么时候恢复：

```bash
log show --last 5m --predicate 'process == "coreaudiod" AND eventMessage CONTAINS "Muter"'
```

## 许可证

[MIT](LICENSE)
