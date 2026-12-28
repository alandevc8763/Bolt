# Bolt 使用說明

[English](GUIDE.md) · [回到 README](../README_TW.md)

## 連線方式

| 類型 | 說明 |
|---|---|
| SSH | 呼叫系統的 `ssh`。`~/.ssh/config` 的主機會自動列出,`ProxyCommand`、`Match`、agent 全部照常運作 |
| gcloud | `gcloud compute ssh`,可選 IAP 或內部 IP,也能從專案匯入 VM |
| AWS SSM | `aws ssm start-session`,可選 profile 與區域,也能匯入執行個體 |
| Telnet | 內建,支援視窗大小、終端類型與 Break。沒有加密,只用在信任的網路 |
| 序列埠 | USB 轉序列線等裝置,可設鮑率、同位檢查、流量控制與 Enter 送出的字元 |
| 大型主機 | TN3270,需要先安裝 `c3270`:`brew install x3270` |
| 自訂指令 | 任意指令,用你的登入 shell 執行,alias 和 function 都可用 |
| 本機終端 | 登入 shell |

在 ⌘K 或主機庫的搜尋列貼上指令後按 Enter,會開啟「新增主機」。Bolt 會辨識 `gcloud compute ssh …`、`aws ssm start-session …`、`ssh …` 和 `user@host`,並填好對應的欄位,按「儲存」才會存下來。含有遠端指令、變數或 Bolt 不認得的參數時,會整條存成「自訂指令」。只想連一次的話,在 ⌘K 選「直接連線,不儲存」。

左下角的「測試連線」會實際登入再斷開,成功時顯示綠色的 OK,失敗時顯示原因。

- SSH 和 gcloud 只登入,不開 shell,也不執行「登入後執行」的指令。`gcloud` 第一次連線時可能會把 SSH 公鑰加到專案或 VM,和平常連線一樣。
- AWS SSM 會開啟一個 session,看到 shell 回應後送出 `exit`。
- Telnet 和大型主機只確認連接埠有回應,序列埠只確認裝置能開啟。
- 其他自訂指令要實際執行才知道結果,所以不能測試。

也可以從命令列開啟:`open -n -a "/Applications/Bolt.app" --args --exec "gcloud compute ssh my-vm"`

## 快捷鍵

| 按鍵 | 動作 |
|---|---|
| ⌘K | 搜尋主機,或貼上連線指令來新增 |
| ⌘T / ⌘N | 本機終端 / 新增主機 |
| ⌘D / ⌘⇧D | 向右 / 向下分割(沿用同一台主機) |
| ⌥⌘I | 同步輸入到所有窗格 |
| ⌥⌘S | 儲存工作區 |
| ⌘] | 下一個窗格 |
| ⌘⇧[ / ⌘⇧] / ⌘1–9 | 切換分頁 |
| ⌘W | 關閉窗格,連線結束後也是 |
| Tab | 列出子指令或參數 |
| ⌘F | 搜尋輸出 |
| ⌘⇧L | 開始或停止記錄 |
| ⌘⇧S / ⌘⇧J / ⌘⇧F / ⌘⇧E | Snippets / 腳本 / 轉發 / 檔案側面板 |
| ⌥⌘E | 雙欄檔案 |
| ⌃` | 展開或收合雙欄檔案下方的終端 |
| ⌘, | 設定(語言、佈景、字型、標色) |
| ⌘⇧H | 開關關鍵字標色 |
| ⌘⇧K | 回到主機庫 |
| ⌘⇧B | 送出 Break(Telnet、序列埠) |
| Enter | 連線中斷後重新連線 |

## 終端自動重連

SSH、gcloud 和 AWS SSM 的終端斷線後會自動重連,間隔 2、5、10、30、60 秒;網路恢復或電腦喚醒時立刻重試。等待時按 Enter 立即重連,按 Ctrl-C 停止。

- **重連後是新的 shell**:原本執行中的程式和所在資料夾不會接續。需要接續時,在遠端用 `tmux` 或 `screen`,例如把「登入後執行」設成 `tmux attach || tmux`。
- **不會重連的情況**:自己登出(包含 `exit` 和 `~.`)、一開始就連不上、登入被拒、主機金鑰不符,或重連時需要輸入密碼卻沒有人回應。連續約 15 分鐘連不上會暫停,等網路恢復再試。
- **SSM 閒置逾時**:會重連一次;如果重連後都沒有輸入,再次逾時就不再重連。
- **不重複執行工作**:主機設定了登入腳本,或「登入後執行」不是單純開啟 shell 時,預設不自動重連。貼上的指令如果帶有遠端指令,也不會重連。
- **同步輸入**:任一窗格重連後會自動關閉同步輸入,確認狀態後再按 ⌥⌘I 開啟。
- **偵測斷線**:Bolt 會替儲存的 SSH 和 gcloud 主機加上 `ServerAliveInterval=30`,約兩分鐘內發現斷線。你在主機參數或 `~/.ssh/config` 設過 `ServerAlive…` 時以你的為準。直接貼上的 `ssh`、`gcloud` 指令不會被改動,所以網路無聲中斷時可能要更久才會發現。
- **關閉**:「設定 → 一般」關閉全部,或在主機編輯器個別設定。

## Tab 指令選單

輸入 `docker` 後按 Tab,會列出 `ps`、`logs` 等子指令。用 ↑↓ 選擇,按 Tab 或 Enter 補上(不會執行),繼續打字可以縮小範圍。只有一個符合時會直接補上。輸入 `-` 再按 Tab 會列出參數,例如 `docker logs -`。

- 支援 docker、docker-compose、podman、kubectl(`k`)、git、systemctl、journalctl、Kafka 指令(kafka-topics、kafka-consumer-groups 等)、gcloud、aws、helm、terraform、npm、brew、apt、dnf / yum 和 tmux。只收錄常用的子指令和參數,清單在 `Resources/completions.txt`。
- 檔名等其他內容照舊由 shell 補完。選單出現時想用 shell 的補完,按 Esc 再按 Tab。
- 遠端不用安裝任何東西,也不會儲存你輸入的內容。`vim` 等全螢幕程式裡不會出現。
- 不需要的話,可以在「設定 → 一般」關閉。

### Pod、容器等名稱

在 `kubectl logs -n kafka ` 後按 Tab 會列出 Pod,`docker logs ` 會列出容器,namespace、context 和 Helm release 也可以。Bolt 是用工具自己的補全功能(`kubectl __complete …`)查詢,只讀取名稱,不會執行你輸入的指令。右下角會顯示是哪台主機、哪個 context 回答的。

- **適用範圍**:本機終端,以及 SSH 和 gcloud(含 IAP)主機。AWS SSM 只有固定清單。
- **支援的工具**:kubectl(`k`)、oc、docker、podman、nerdctl、helm、gh、minikube 和 kind。其他用 Cobra 寫的工具(例如 flux)第一次按 Tab 時 Bolt 會在背景檢查,下一次按 Tab 會問你要不要允許;也可以在「設定 → 一般」先加入。沒有這個功能的工具不會被執行。
- **遠端主機會另開一條連線**:第一次按 Tab 時登入,經 IAP 可能要等幾秒,閒置 5 分鐘後關閉。只用已儲存的密碼,不會跳出視窗;連不上時一分鐘內不再試,Tab 交給 shell。
- **它不是你眼前的 shell**:用 `export` 改過的 `KUBECONFIG` 不會生效,請看右下角的 context 確認。寫在指令前面的 `KUBECONFIG=… kubectl` 則可以。
- **這些情況照舊交給 shell**:前面有 `sudo`、指令裡有變數或 `~`、又 `ssh` 或切換使用者到別處(依提示字元的 `user@host` 判斷),以及設了登入腳本或「登入後執行」的主機(`tmux` 除外)。

## Snippets

⌘⇧S 開啟側面板。▶ 會在目前的終端執行,旁邊的按鈕只插入文字、不按 Enter;右鍵可以送到分頁裡的所有窗格。
在 ⌘K 裡也能搜尋並執行片段。多行片段執行時會逐行送出。

## 腳本自動化

⌘⇧J 開啟側面板。腳本可以用 Python、Shell 或 JavaScript 寫,功能相同:

```python
from bolt import *
import re

wait_for("Username:")
send_line("admin")
wait_for("Password:")
send_line(ask_password("設備密碼"))   # 不會存檔
wait_for("#")
send_line("show version")
print("版本", re.search(r"Version (\S+)", read_until("#"))[1])
```

```bash
bolt wait-for "Username:"
bolt send-line "admin"
bolt wait-for "Password:"
bolt send-line "$(bolt ask-password "設備密碼")"
bolt wait-for "#"
bolt send-line "show version"
echo "版本 $(bolt wait-for -r 'Version (\S+)')"
```

```js
waitFor("Username:");
sendLine("admin");
waitFor("Password:");
sendLine(askPassword("設備密碼"));
```

| Python | Shell(`bolt …`) | JavaScript | 用途 |
|---|---|---|---|
| `send` / `send_line` | `send` / `send-line` | `send` / `sendLine` | 送出文字 / 送出並按 Enter |
| `wait_for(樣式, 秒)` | `wait-for [-r] [-t 秒] 樣式` | `waitFor` | 等文字出現,預設 30 秒。逾時會停止腳本 |
| `read_until(樣式, 秒)` | `read-until [-r] [-t 秒] 樣式` | `readUntil` | 同上,傳回比對位置之前的輸出 |
| `expect([樣式…], 秒)` | `expect [-r] [-t 秒] 樣式…` | `expect` | 最先出現的是第幾個(從 0 起),逾時為 -1 |
| `ask` / `ask_password` | `ask` / `ask-password` | `ask` / `askPassword` | 跳出輸入框 |
| `screen` / `sleep` / `log` / `send_break` | `screen` / `sleep` / `log` / `send-break` | `screen` / `sleep` / `log` / `sendBreak` | 目前畫面 / 等待 / 顯示狀態 / 送出 Break |
| `host.name` `.address` `.user` | `$BOLT_HOST_NAME` `_ADDRESS` `_USER` | `host.name` `.address` `.user` | 目前主機的設定 |

- 樣式可以是正規表示式:Python 用 `re.compile()`,Shell 加 `-r`,JavaScript 用 `/…/`。
- 按取消時,Python 和 JavaScript 得到 `None` / `null`,拿去送出會停止腳本;Shell 會直接停止。
- Shell 的 `bolt` 指令失敗時,Bolt 會終止整個腳本,不需要 `set -e`。Python 會丟出 `BoltError`,可以用 `try` 處理。
- Python 和 Shell 腳本在**你的電腦**上以你的帳號執行,能讀寫你的檔案,工作目錄是家目錄。只執行你信任的腳本。
- 有 `#!` 開頭就用它指定的程式(例如 venv 的 Python),否則用 PATH 裡的 `python3` 或 `/bin/bash`。
- `print`、`echo` 和錯誤訊息會顯示在終端下方,保留最後 500 行。腳本沒有標準輸入,要輸入請用 `ask`。

主機編輯器的「登入時執行腳本」會在每次連線(包含重連)時自動執行。腳本存在
`~/Library/Application Support/Bolt/Scripts/`,是明文,請不要把密碼寫進去。
JavaScript 若有完全沒呼叫上述函式的無窮迴圈,無法用「停止」中斷;Python 和 Shell 可以。

## 工作區

把常一起用的主機開好、分割好,按 ⌥⌘S 存成工作區。之後從主機庫的「工作區」、⌘K 或「檔案 → 開啟工作區」一次全部打開。工作區只記錄主機和分割配置,不含畫面內容;主機設定改過後,會用新的設定連線。

## 同步輸入

分割畫面後按 ⌥⌘I,鍵盤輸入、貼上和 Snippets 會同時送到分頁裡的所有窗格。開啟時上方會有橘色提示,窗格也有橘框;已斷線的窗格不會收到。腳本仍只在自己的窗格執行。

## 主機庫與群組

「主機庫」分頁(⌘⇧K)是首頁:左側切換主機、轉發、Snippets、腳本和連線紀錄,右側以卡片或清單顯示。雙擊主機就會連線,每個連線是上方的一個分頁。

- **群組**可以有子群組。單擊進入,用上方的路徑返回。在主機或 Snippets 的「群組」欄位填 `kafka/qa` 也會自動建立。
- **移動**:把卡片拖到群組上,或按右鍵選「移到群組」。按住 ⌘ 點選可以一次移動多台。
- **刪除群組**只會移除群組本身,裡面的主機和子群組會移到上一層。
- `~/.ssh/config` 的主機也能分組。分組記在 Bolt 裡,不會改動你的 SSH config。
- **搜尋列**一律搜尋所有群組,也可以直接貼上連線指令再按 Enter。

### 顏色

在主機或群組上按右鍵 →「顏色」,例如把正式環境的群組設成紅色。群組裡的主機和子群組會跟著套用,也可以個別指定。卡片、分頁和終端背景都會帶上顏色;圖示顏色仍代表連線方式。

### 標籤

在主機的右鍵選單或編輯器加標籤,一台可以有多個。點上方的標籤可以跨群組篩選,選多個時只列出全部符合的主機;在標籤上按右鍵可以改名或移除。`~/.ssh/config` 的主機也能加,只記在 Bolt 裡。圖示顏色代表連線方式,例如 AWS 是橘色。

## Keychain

- **身分**:把使用者名稱、金鑰和密碼存成一份,讓多台 SSH 主機共用。主機上自己填的欄位優先。
- **金鑰**:列出 `~/.ssh` 的私鑰、類型和指紋,可以產生新金鑰、複製公鑰,或記住密語。Bolt 不會複製金鑰檔,也不會覆蓋現有的檔案。

密碼和密語存在這台 Mac 的登入鑰匙圈,不會同步到 iCloud,也不會寫進 Bolt 的設定檔或指令參數。

- 密碼只在 ssh 詢問「這台主機、這個使用者」時填入,跳板機、OTP 和更改密碼的詢問都不會自動填。
- 每次連線只試一次,錯誤時回到終端讓你輸入,避免帳號被鎖。
- 終端、檔案傳輸和轉發都適用。身分只能用在 SSH 類型的主機;記住的金鑰密語也適用於 `~/.ssh/config` 和 gcloud 主機。
- 這個 App 沒有 Apple 開發者簽章,所以更新版本後,macOS 會再問一次是否允許讀取鑰匙圈。

## Known Hosts

列出 `~/.ssh/known_hosts` 和 `google_compute_known_hosts` 的主機金鑰指紋,可以搜尋、複製與刪除。刪除前會把原檔另存成 `.bolt-backup`。已雜湊的項目要輸入完整的主機名稱才找得到。

## AWS SSM

需要 [AWS CLI](https://aws.amazon.com/cli/) 和 Session Manager plugin(`brew install --cask session-manager-plugin`)。

- 在 ⌘K 貼上 `aws ssm start-session --target i-… --region … --profile …` 再按 Enter,會自動填好各欄位。
- 「檔案 → 從 AWS 匯入…」列出 Systems Manager 管理的執行個體,需要 `ssm:DescribeInstanceInformation` 權限。有 `ec2:DescribeInstances` 時會顯示 Name 標籤。
- 轉發的目標可以是執行個體本身,也可以是它連得到的其他主機,例如 RDS。閒置逾時斷線後會自動重連。
- 登入後預設是 `sh`,想用 bash 就在「登入後執行」填 `bash -l`。
- 憑證過期時會直接提示,Bolt 不會保存或更新 AWS 憑證。

### 傳檔案

在 SSM 終端按右上角的「檔案」,第一次會問登入方式:

- **使用者**:執行個體上的帳號。Amazon Linux 通常是 `ec2-user`,Ubuntu 是 `ubuntu`。看得到哪些檔案由這個帳號決定,可能和終端裡的 `ssm-user` 不同。
- **臨時金鑰**:Bolt 在這台 Mac 產生一把金鑰,每次連線時用 EC2 Instance Connect 把公鑰送到執行個體,60 秒後失效。需要 `ec2-instance-connect:SendSSHPublicKey` 權限,執行個體也要裝有 EC2 Instance Connect(Amazon Linux 和 Ubuntu 通常已內建)。
- **金鑰檔**:公鑰已經在執行個體上時使用。`mi-…` 開頭的機器只能用這種。

檔案走 SSM 的 SSH 通道(`AWS-StartSSHSession`),不用開放任何連接埠,但執行個體要有開 sshd。登入方式會存在主機設定裡,之後可以在編輯主機時修改。

## 語言、外觀與標色

「設定」(⌘,)的「一般」可以選擇語言:跟隨系統、English 或繁體中文,下次開啟時生效。其他變更會立即套用到所有開啟中的終端。

- **佈景**:Bolt、Dracula、Tokyo Night、Nord、Gruvbox、Solarized Dark / Light、GitHub Light。介面會跟著變成深色或淺色。
- **自訂配色**:「新增佈景…」會從目前的佈景複製一份,可以改背景、文字、強調色和 16 個終端色。「匯入…」可以讀 iTerm2 的配色檔(`.itermcolors`)。在佈景上按右鍵可以複製和匯出,自訂的佈景還可以編輯和刪除。
- **字型**:列出已安裝的等寬字型。大小也可以用 ⌘= / ⌘- 調整。
- **標色**:預設標出錯誤、警告、成功和 IP。每條規則是一組用逗號分隔的關鍵字(不分大小寫,英文只比對完整單字),或一個正規表示式。⌘⇧H 可以整個開關。

標色只影響顯示,不會改變複製的內容、連線紀錄和腳本讀到的文字。程式自己上色、反白或變淡的文字維持原樣。
關鍵字剛好跨行折斷時不會標色。太慢的正規表示式會暫停使用,並在設定裡標示。

## 檔案傳輸(SFTP)

按終端右上角的「檔案」(⌘⇧E),會在旁邊開啟目前這台主機的檔案。從 Finder 拖進清單就會上傳,拖到 Finder 就會下載。面板下方的「雙欄」(⌥⌘E)會把 Mac 和主機左右並排。

- 支援 SSH、gcloud(含 IAP)、AWS SSM 和 `~/.ssh/config` 的主機,也支援直接貼上執行的 `ssh …`、`gcloud compute ssh …`。
  指令含有 `|`、`$` 等 shell 語法或 `--command` 時不支援。
- **上傳**:把檔案或資料夾從 Finder 拖進清單,或按「上傳…」。遠端有同名項目時會先詢問。
- **下載**:把檔案或資料夾拖到 Finder 或桌面;也可以雙擊檔案或選取後按「下載」,存到「下載項目」;右鍵可以選其他位置。本機有同名檔案時會存成 `a 2.txt`,不會覆蓋。
- 傳輸中的內容先寫進 `.bolt-part-…` 暫存檔,完成才換成正式檔名。取代別人擁有的檔案,或資料夾不能寫入時,會直接寫入原檔以保留擁有者,這時中斷會留下不完整的檔案。
- 連到資料夾的捷徑、named pipe 和裝置檔會略過並列出。
- 這是另外一條 SSH 連線,所以可能要再輸入一次 OTP,或沒有存在 Keychain 的密碼。
- **整理檔案**:右鍵可以改名、刪除和修改權限;「⋯」選單可以新增資料夾。刪除會直接從伺服器移除,無法復原,所以會先詢問。
- **續傳**:中途斷線或取消後,按「繼續傳輸」會重新連線並從停下的地方接著傳。未完成的部分暫存成 `.bolt-part-…`,按 ✕ 移除該筆傳輸或中斷 SFTP 時會清掉;結束 Bolt 後就不能續傳。
- **直接編輯**:右鍵 →「編輯」會用文字編輯器開啟,每次存檔都會自動上傳。如果遠端的檔案同時被別人改過,會先詢問。單檔上限 20 MB;編輯器可以在「⋯」→「選擇編輯器…」更換。
- **複製到其他主機**:右鍵 →「複製到其他主機…」,選主機和資料夾。檔案會經過這台 Mac,但不會存下來,兩台主機不需要互相連得到。
- **雙欄檔案**:按 ⌥⌘E,或在主機上按右鍵 →「瀏覽檔案」,會開一個左右並排的「檔案」分頁。每一欄可以選「我的 Mac」或一台主機。按欄位上方的名稱就能換主機,排法和「主機」頁一樣,有群組、標籤和搜尋;使用中的主機列在最上面。
  把檔案拖到另一欄就會上傳、下載或在主機間複製;拖到資料夾上會放進那個資料夾。雙擊檔案或選取後按下方的按鈕也可以。
  點欄位標題可以依名稱、大小或時間排序。遠端也可以接受從 Finder 拖進來的檔案。關閉分頁不會中斷進行中的傳輸。
- **下方的終端**:雙欄檔案下方是右欄主機的終端;只有左欄是主機時,就用左欄那台。已經開著的終端會直接移到這裡,執行中的程式不會中斷;沒有的話,檔案連上後會自動開一個。兩欄都是主機時,可以在標題列切換。拖曳標題列上緣調整高度,按標題收合,按右邊的按鈕單獨顯示。游標在終端時,⌘W 只會關閉終端。
- **SCP**:伺服器沒開 SFTP 時,按「改用 SCP…」並輸入遠端路徑。SCP 不能瀏覽和續傳,上傳會直接取代同名檔案。

## Port forwarding

⌘⇧F 開啟側面板,支援本機(`-L`)、遠端(`-R`)和 SOCKS5(`-D`)轉發,可經由 SSH、gcloud 或 SSH config 主機。AWS SSM 主機只支援本機(`-L`)轉發。
每條轉發是獨立的背景連線,不需要另外開分頁。需要輸入密碼或確認主機金鑰時,按「顯示終端」。
曾經成功的轉發斷線後會自動重連(間隔 2、5、10、30、60 秒,網路恢復或電腦喚醒時立刻重試)。登入被拒或
主機金鑰不符時會停下來等你處理。Bolt 啟動時不會自動開始轉發。

## 連線紀錄

⌘⇧L 開始或停止記錄目前的窗格;「終端」選單可以改成自動記錄新連線(預設關閉)。
紀錄是純文字,每行有時間,存在 `~/Library/Logs/Bolt/日期/`,權限 0600。`vim`、`top` 這類全螢幕程式的內容會略過。
只記錄終端顯示的內容,沒有顯示出來的密碼不會被記下,但輸出中的敏感資料會。檔案不會自動刪除。

## 更新

Bolt 每天向 GitHub 查詢一次有沒有新版,有的話會在右上角顯示「更新」按鈕。按下之前不會下載或安裝任何東西。按下後會下載並驗證新版,中斷進行中的連線前會先詢問,然後以新版重新開啟。任何一步失敗都會保留目前的版本。

也可以隨時從選單「Bolt → 檢查更新…」手動檢查,或在「設定 → 一般」關閉每天的檢查。更新後 macOS 可能會再問一次是否允許 Bolt 讀取鑰匙圈。

## 資料與安全

主機、片段與轉發存在 `~/Library/Application Support/Bolt/`(JSON,權限 0600)。密碼只有在你選擇儲存時,
才會放進 macOS 鑰匙圈;金鑰檔不會被複製。驗證由 ssh、ssh-agent 與 gcloud 進行。自訂指令和片段是明文,請不要把密碼寫進去。
