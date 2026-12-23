# Bolt

原生 macOS 連線管理終端機。每台主機最後都是一條在 PTY 裡執行的指令,所以終端機能連的,Bolt 就能連:
`ssh`、`gcloud compute ssh`、`ProxyCommand`、`aws ssm start-session`、`kubectl exec`……

## 建置

只需要 Xcode Command Line Tools(macOS 14 以上):

```bash
./build.sh
```

```bash
./build.sh test
```

產物是 `build/Bolt.app`。

## 連線方式

| 類型 | 說明 |
|---|---|
| SSH | 呼叫系統的 `ssh`。`~/.ssh/config` 的主機會自動列出,`ProxyCommand`、`Match`、agent 全部照常運作 |
| gcloud | `gcloud compute ssh`,可選 IAP 或內部 IP,也能從專案匯入 VM |
| 自訂指令 | 任意指令,用你的登入 shell 執行,alias 和 function 都可用 |
| 本機終端 | 登入 shell |

也可以從命令列開啟:`open -n -a "$PWD/build/Bolt.app" --args --exec "gcloud compute ssh my-vm"`

## 快捷鍵

| 按鍵 | 動作 |
|---|---|
| ⌘K | 搜尋主機,或直接輸入指令執行 |
| ⌘T / ⌘N | 本機終端 / 新增主機 |
| ⌘D / ⌘⇧D | 向右 / 向下分割(沿用同一台主機) |
| ⌘] | 下一個窗格 |
| ⌘⇧[ / ⌘⇧] / ⌘1–9 | 切換分頁 |
| ⌘W | 關閉窗格 |
| ⌘F | 搜尋輸出 |
| ⌘⇧L | 開始或停止記錄 |
| ⌘⇧S / ⌘⇧F | Snippets / 轉發側面板 |
| Enter | 連線中斷後重新連線 |

## Snippets

⌘⇧S 開啟側面板。▶ 會在目前的終端執行,旁邊的按鈕只插入文字、不按 Enter;右鍵可以送到分頁裡的所有窗格。
在 ⌘K 裡也能搜尋並執行片段。多行片段執行時會逐行送出。

## Port forwarding

⌘⇧F 開啟側面板,支援本機(`-L`)、遠端(`-R`)和 SOCKS5(`-D`)轉發,可經由 SSH、gcloud 或 SSH config 主機。
每條轉發是獨立的背景連線,不需要另外開分頁。需要輸入密碼或確認主機金鑰時,按「顯示終端」。
曾經成功的轉發斷線後會自動重連(間隔 2、5、10、30、60 秒,網路恢復或電腦喚醒時立刻重試)。登入被拒或
主機金鑰不符時會停下來等你處理。Bolt 啟動時不會自動開始轉發。

## 連線紀錄

⌘⇧L 開始或停止記錄目前的窗格;「終端」選單可以改成自動記錄新連線(預設關閉)。
紀錄是純文字,每行有時間,存在 `~/Library/Logs/Bolt/日期/`,權限 0600。`vim`、`top` 這類全螢幕程式的內容會略過。
只記錄終端顯示的內容,沒有顯示出來的密碼不會被記下,但輸出中的敏感資料會。檔案不會自動刪除。

## 資料與安全

主機、片段與轉發存在 `~/Library/Application Support/Bolt/`(JSON,權限 0600)。Bolt 不儲存密碼或金鑰,
驗證交給 ssh、ssh-agent 與 gcloud。自訂指令和片段是明文,請不要把密碼寫進去。

## 結構

- `Sources/Core`:主機模型、指令組裝、SSH config、gcloud、片段與轉發,不依賴 UI,由 `Tests/main.swift` 測試
- `Sources/App`:SwiftUI 介面與終端工作階段
- `Vendor/SwiftTerm`:終端核心(MIT),修改記錄在 `BOLT_CHANGES.md`

## 授權

Bolt 採用 [MIT 授權](LICENSE)。內含的 SwiftTerm 也是 MIT,版權聲明見 [Vendor/SwiftTerm/LICENSE](Vendor/SwiftTerm/LICENSE)。
