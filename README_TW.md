<div align="center">
  <img src="docs/img/icon.png" alt="" width="128" />
  <h1>Bolt</h1>
  <p><b>原生 macOS 終端機與連線管理工具,直接執行你自己的 ssh、gcloud 和 aws 指令。</b></p>
  <p><a href="README.md">English</a> · 繁體中文 · <a href="https://alandevc8763.github.io/Bolt/zh-Hant/">網站</a></p>
  <a href="https://github.com/alandevc8763/Bolt/stargazers"><img src="https://img.shields.io/github/stars/alandevc8763/Bolt?style=flat-square" alt="Stars"></a>
  <a href="https://github.com/alandevc8763/Bolt/releases"><img src="https://img.shields.io/github/v/release/alandevc8763/Bolt?label=version&style=flat-square" alt="Version"></a>
  <a href="https://github.com/alandevc8763/Bolt/actions/workflows/check.yml"><img src="https://img.shields.io/github/actions/workflow/status/alandevc8763/Bolt/check.yml?branch=main&style=flat-square&label=check" alt="Check"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg?style=flat-square" alt="License"></a>
</div>

<p align="center">
  <img src="docs/img/vault-zh-Hant.png" alt="依群組與標籤整理的主機" width="1000" />
</p>

## 功能

- **什麼都能連**:SSH、`gcloud compute ssh`、AWS SSM、Telnet、序列埠、TN3270,以及任何能在終端機執行的指令
- **沿用你的 SSH config**:自動列出 `~/.ssh/config` 的主機,`ProxyCommand`、`Match` 和 agent 照常運作
- **群組與標籤**:群組可以有子群組,標籤可以跨群組篩選,也能從 Google Cloud 和 AWS 匯入
- **分頁、分割畫面與 ⌘K**:貼上連線指令就能新增主機,也能搜尋主機、片段和腳本
- **Tab 指令選單**:列出 docker、kubectl、git、Kafka 等指令的子指令,以及主機上的 Pod 和容器
- **檔案與轉發**:SFTP 也能經由 IAP 使用,有側面板和雙欄兩種瀏覽方式,可續傳、直接編輯和主機間複製,終端和 port forwarding 斷線會自動重連
- **多台主機**:工作區、同步輸入,以及用顏色區分正式與測試環境
- **自動化**:指令片段,以及能等待輸出再回應的 Python、Shell、JavaScript 腳本
- **Keychain**:多台主機共用身分、記住金鑰密語,存在 macOS 鑰匙圈,不會同步
- **輕巧、只在本機**:約 5.5 MB 的 Swift App,沒有 Electron、帳號、同步或遙測

## 快速開始

需要 macOS 14 以上。下載檔支援 Apple Silicon;Intel Mac 請自行建置。

**用腳本安裝**

```bash
curl -fsSL https://raw.githubusercontent.com/alandevc8763/Bolt/main/install.sh | bash -s -- --lang zh-Hant
```

會把最新版裝到 `/Applications`;無法寫入時改裝到 `~/Applications`,不會使用 `sudo`。有新版時 Bolt 會提示,按「更新」就會下載、驗證並重新開啟;再執行一次這行指令也可以更新。

**或直接下載**

從[下載頁面](https://github.com/alandevc8763/Bolt/releases/latest)取得 zip,把 `Bolt.app` 移到「應用程式」。Bolt 沒有經過 Apple 公證,第一次開啟會被 macOS 擋下,請到「系統設定 → 隱私權與安全性」按「強制打開」。

**或自行建置**

只需要 Xcode Command Line Tools。

```bash
git clone https://github.com/alandevc8763/Bolt.git && cd Bolt && ./build.sh
```

**開始使用**

```text
⌘K   gcloud compute ssh my-vm --tunnel-through-iap     貼上後按 Enter,測試並儲存
⌘N   新增主機       ⌘D    分割終端
⌘⇧K  回到主機庫     ⌘⇧E   瀏覽主機上的檔案
```

<details>
<summary><strong>其他安裝方式</strong></summary>

指定版本,或安裝到其他資料夾:

```bash
curl -fsSL https://raw.githubusercontent.com/alandevc8763/Bolt/main/install.sh | bash -s -- 0.10.0
curl -fsSL https://raw.githubusercontent.com/alandevc8763/Bolt/main/install.sh | bash -s -- --prefix "$HOME/Applications"
```

有些連線需要另外的工具:`gcloud`;`aws` 和 Session Manager plugin;大型主機需要 `c3270`(`brew install x3270`)。

**移除**:把 `Bolt.app` 丟到垃圾桶。主機設定留在 `~/Library/Application Support/Bolt`,紀錄在 `~/Library/Logs/Bolt`,儲存的密碼在「鑰匙圈存取」裡名為「Bolt」的項目。

</details>

## 畫面

**Tab 指令選單**:按 Tab 列出子指令,或主機上的 Pod 和容器,用 ↑↓ 選擇。右下角會顯示是哪台主機、哪個 context 回答的。

<p align="center">
  <img src="docs/img/tab-zh-Hant.png" alt="Tab 選單列出主機上的 Pod" width="1000" />
</p>

**雙欄檔案與終端**(⌥⌘E):兩欄各自選你的 Mac 或任一台 SSH、gcloud、AWS SSM 主機,把檔案拖過去就能傳。下方是同一台主機的終端,可以調整高度或收合。

<p align="center">
  <img src="docs/img/files-zh-Hant.png" alt="並排的 Mac 與遠端主機檔案,下方是主機的終端" width="1000" />
</p>

**自訂配色**:自己調整顏色,或匯入 iTerm2 配色檔,編輯時有即時預覽。

<p align="center">
  <img src="docs/img/themes-zh-Hant.png" alt="佈景清單與佈景編輯器" width="1000" />
</p>

**標色與 Snippets**:錯誤、警告和 IP 位址會自動標色,常用指令放在側面板。

<p align="center">
  <img src="docs/img/terminal-zh-Hant.png" alt="關鍵字標色的終端與 Snippets 面板" width="1000" />
</p>

## 語言

支援英文與繁體中文。Bolt 會跟隨 Mac 的系統語言,其他語言一律顯示英文;也可以到「設定」(⌘,)的「一般」自行選擇。安裝腳本預設顯示英文,加上 `--lang zh-Hant` 會改成中文。

## 安全

- 連線由你自己的 `ssh`、`gcloud` 和 `aws` 進行,驗證與加密都由它們負責
- 只有你選擇儲存時,密碼才會放進 macOS 鑰匙圈;只會送給所屬的主機,每次連線一次
- 不會改動 `~/.ssh/config`,也不會複製私鑰
- 片段、自訂指令和腳本是明文,請不要把密碼寫進去

細節、已知限制和回報方式見 [SECURITY.md](SECURITY.md)(英文)。

## 文件

- [使用說明](docs/GUIDE_TW.md):所有功能、快捷鍵和腳本 API
- [參與開發](CONTRIBUTING.md)(英文):建置、專案架構與原則
- [安全性](SECURITY.md)(英文)

AWS SSM、序列埠和 TN3270 目前只用模擬設備測過。用在真實設備上的結果,歡迎到 [issues](https://github.com/alandevc8763/Bolt/issues) 回報。

## 授權

[MIT](LICENSE)。內含 Miguel de Icaza 等人開發的 [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm),同樣採用 [MIT 授權](Vendor/SwiftTerm/LICENSE)。
