# AspaceI

AspaceI 是 macOS 選單列工具，集中管理 Claude、Codex、Antigravity 的多個帳號：看額度、切換帳號、用不同帳號同時開多個 App 實例。

- 選單列最多同時顯示 3 個帳號的額度：`{icon} abc 12% 40% | …`（`abc` 為三字短名稱）
- 不建立主視窗、不顯示 Dock 圖示
- 憑證只存在這台 Mac 的 Keychain，沒有 AspaceI 自己的伺服器

目前版本：26.12.31　作者：Huang Youci

## 功能

### 額度

每個服務一張卡片，欄位依服務實際提供的額度週期顯示：

| 服務 | 段（5 小時） | 週 | 月 | 方案 |
| --- | :---: | :---: | :---: | --- |
| Codex | ● | ● | | Plus / Pro 5x / Pro 20x … |
| Claude | ● | ● | | Pro / Max 5x / Max 20x … |
| Antigravity | ● | ● | | Free / Pro / Ultra |

- 每 5 分鐘自動更新，粗體為目前使用中的帳號。
- Codex Pro 帳號若只回傳週額度，就只顯示週欄位。
- Codex 的方案代碼 `pro` 無法區分 5x／20x，會顯示為 Pro 20x；只有 `prolite` 會顯示 Pro 5x。

### 帳號

**加入帳號**有三種方式：

| 方式 | Codex | Claude | Antigravity |
| --- | --- | --- | --- |
| 瀏覽器登入 | OpenAI OAuth | Claude OAuth（貼回授權碼） | Google OAuth |
| 讀取這台 Mac | `~/.codex/auth.json` | Claude Code 的 Keychain 或 `~/.claude/.credentials.json` | `~/.gemini/jetski-standalone-oauth-token` |
| 貼上或拖入 | `auth.json` 內容 | `.credentials.json` 內容、`sk-ant-oat…` | refresh token（`1//…`）或 token 檔 |

貼上的內容會自動辨識服務與格式。

**切換帳號**（⋮ 選單）：

- **Codex、Antigravity**：寫入官方 App 讀取的登入檔，App 開著時會先確認、關閉，再以新帳號重新開啟。
- **Claude**：官方 App 的登入存在加密儲存，無法由外部寫入，只能在 AspaceI 內標記為目前帳號。

GitHub Copilot 已於 26.10.12 之後移除；舊版加入的 GitHub 帳號會在啟動時連同 Keychain 裡的 token 一起刪除。

**Token 保活**：Codex、Claude 的 token 會在過期前自動換新；正在官方 App 中使用的帳號交由官方 App 換新，避免互相把對方登出。

### 用量

讀這台 Mac 上 Claude Code 與 Codex 的對話紀錄，依使用者時區列出今日每小時、7 日／30 日／全部每日，以及各模型的輸入／輸出／快取 token。

- 只讀本機檔案，不上傳。
- 用量另存一份在 AspaceI 自己的歷史裡，對話紀錄刪掉之後統計仍在。
- 費用是照 API 牌價估算（價格表取自 LiteLLM，與 ccusage 同源），不是訂閱實際付的金額。
- 價格表每 6 小時自動檢查更新，新模型上市或調價不必更新 App；目前用的日期在「設定 > 關於 > 價格表」。
- 設定頁可匯出成 CSV。
- 細節見 `dev-only/usage-stats/overview.md`。

### 實例

依 Antigravity、Claude、Codex 分組。每組第一個是預設實例（就是平常打開的 App），可另外新增實例，各自使用獨立的資料夾與帳號，同時執行互不干擾。

新增的實例會以一份 App 複本開啟，Dock 圖示右下角標上與選單列相同的三字短名稱，用來分辨同時開著的多個 Claude／Codex。滑鼠移到 Dock 圖示上會顯示「App 名稱 - 帳號名稱」。複本不修改 App 內容、不重新簽署。

App 有更新、或某個實例已經比其他的新時，該組會出現「更新並重開」，按下後同一個 App 的實例全部關閉、更新，再以同一版開回來。

短名稱取帳號名稱前三字；前三字和別的帳號相同時，保留前兩字、第三字改取第一個不同的字，完全相同則改為 1、2、3。

實例資料位於 `~/Library/Application Support/AspaceI/Instances/`。

### 螢幕互換

設定 > 一般 > 螢幕互換。選兩個螢幕、錄一組快捷鍵，按下去兩邊的視窗整批對調；位置與大小依兩個螢幕的可用範圍等比換算。可以設定多組（例如三個螢幕兩兩互換）。

- 需要在「系統設定 > 隱私權與安全性 > 輔助使用」允許 AspaceI。
- 只搬目前畫面上看得到的視窗；最小化、全螢幕、其他桌面空間裡的視窗留在原處。
- 快捷鍵至少要含 ⌘、⌥、⌃ 其中一個；錄製時按 ⎋ 取消、⌫ 清除。
- 動畫需要「螢幕錄製」權限：AspaceI 只在按下互換時截兩個螢幕的畫面做滑動效果，不錄影、不存檔，動畫結束就丟掉。沒有權限時直接搬、沒有動畫。

### 任務管理

設定 > 一般 > 任務管理。選一個螢幕，左邊側欄列出所有正在跑的 Claude、Codex、Antigravity，每個一張卡片：即時縮圖、額度（剩 25% 以下黃色、10% 以下紅色）、正在做的對話（藍圈進行中、綠點做完輪到你、灰點看過了）。右邊放大選中的那個；點卡片切換，點某個對話直接開到那個對話，視窗關掉收起來的也從這裡叫回來。同一個螢幕上的其他視窗列在下面，點了拉到最前面。⌃1 到 ⌃9 依側欄由上往下切換。

拖曳中間的縫調整側欄寬度，右邊的視窗自動填滿剩下的空間；拖到很窄會收成一條，往右拖展開；連點兩下還原。在設定主頁選螢幕、按開始即可。

- 需要輔助使用權限；縮圖另需螢幕錄製權限，沒有時只顯示平台圖示。
- 沒選中的視窗疊在工作區後面；結束時放回開啟前的位置。

### 螢幕全黑

設定 > 一般 > 螢幕全黑。所有螢幕蓋上黑幕，內建螢幕亮度降到最低（外接螢幕只蓋黑）；按滑鼠或按任意鍵恢復原本畫面與亮度，移動滑鼠不會。

### 設定

- 一般：登入時開啟、螢幕互換、任務管理、螢幕全黑
- Menu bar：額度類型、顯示的帳號
- 資料：匯入／匯出帳號、匯出用量
- 關於：作者、版本、價格表、隱私政策、使用條款

## 安裝

目前不提供預先建置的下載檔，請自行從原始碼建置。

需求：macOS 15 以上、Xcode 16 以上（Swift 6.2）。

```bash
git clone https://github.com/huangyouci/macOSapp-AspaceI.git
cd macOSapp-AspaceI
./scripts/build-app.sh
cp -R dist/AspaceI.app /Applications/
open /Applications/AspaceI.app
```

### 簽署與 Keychain 授權

`build-app.sh` 會自動挑選 Keychain 中第一個 Apple Development 或 Developer ID 憑證簽署；找不到時改用 ad-hoc 簽署。

- **有開發者憑證**（免費 Apple ID 登入 Xcode 即可產生）：簽署身分固定，重新建置後 Keychain 按一次「永遠允許」就不會再問。
- **ad-hoc 簽署**：每次重新建置都視為不同的 App，macOS 會再次詢問 Keychain 授權。

### 更新

```bash
git pull
./scripts/build-app.sh
osascript -e 'tell application "AspaceI" to quit'
rm -rf /Applications/AspaceI.app
cp -R dist/AspaceI.app /Applications/
open /Applications/AspaceI.app
```

直接蓋過舊版會把兩版的檔案混在一起，簽章失效，所以先刪掉舊的 App。

帳號與實例資料不在 App 內，更新不會遺失。

## 從 Cockpit Tools 搬家

1. 在 Cockpit Tools 匯出帳號 JSON。
2. AspaceI「設定 → 匯入帳號 → 選擇檔案…」選那個檔案。

支援 Codex、Claude（OAuth 與 setup token）、Antigravity 帳號（GitHub Copilot 帳號會略過）。Cockpit 的 Claude Desktop 帳號是加密保存且不會被匯出，需要在 AspaceI 重新以瀏覽器登入。

## 匯入匯出格式

匯出檔為 AspaceI 自有格式（`aspacei.accounts` v1），**內含可直接登入的 token**，檔案權限為 `0600`。請勿上傳到雲端硬碟、Issue 或聊天室；用完建議刪除。

## 資料存放位置

| 資料 | 位置 |
| --- | --- |
| Token、refresh token | Keychain：`com.huangyouci.AspaceI` / `credentials-vault` |
| 帳號清單、額度快取 | `~/Library/Application Support/AspaceI/` |
| 用量歷史 | `~/Library/Application Support/AspaceI/usage-history.plist` |
| 自動更新的價格表 | `~/Library/Application Support/AspaceI/model-prices.json` |
| 實例設定與資料夾 | `~/Library/Application Support/AspaceI/` |
| 實例用的 App 複本 | `~/Library/Application Support/AspaceI/Apps.noindex/` |
| 螢幕互換組合與快捷鍵 | `UserDefaults`：`displaySwapRules`、`displaySwapAnimates` |
| 任務管理螢幕、側欄寬度、是否收起 | `UserDefaults`：`taskModeDisplay`、`taskModeSidebarWidth`、`taskModeSidebarCollapsed` |

完整移除：結束 App、刪除 `/Applications/AspaceI.app` 與上述資料夾，並在「鑰匙圈存取」刪除 `com.huangyouci.AspaceI` 項目。

## 安全與限制

- 網路連線只會連往各服務供應商（OpenAI、Anthropic、Google），以及 GitHub 上的 LiteLLM 公開價格表（只下載，不送出用量或帳號資料）。
- 程式碼中的 OAuth client ID／secret 是各官方桌面與命令列工具公開內建的值，不是個人憑證；Google 對「已安裝應用程式」類型的 secret 不視為機密。
- 額度與登入使用的是官方工具內部介面，並非公開 API，供應商改版時可能失效，也可能不符合其服務條款，請自行評估。
- 本專案與 OpenAI、Anthropic、Google 無任何關係。

回報安全問題請見 [SECURITY.md](SECURITY.md)，請勿在 Issue 中貼出 token 或 `auth.json`。

## 開發

```bash
swift build
swift test
swift run AspaceI
```

架構與憑證處理細節見 `dev-only/`。貢獻方式見 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 授權

[MIT](LICENSE)

- [隱私政策](https://huangyouci.com/privacy)
- [使用條款](https://huangyouci.com/terms)
